-- Preview-only transport. Queue entries snapshot the message for safe retries.
create table drop_private.customer_mail_queue (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null,
 store_id text not null references public.stores(id),
 event text not null,
 recipient text not null check (recipient = 'akcesoriapro@gmail.com'),
 sender text not null,
 subject text not null,
 body text not null,
 status text not null default 'queued' check (status in ('queued','sending','retry','sent','failed')),
 queued_at timestamptz not null default now(),
 next_attempt_at timestamptz not null default now(),
 first_attempt_at timestamptz,
 attempts integer not null default 0 check (attempts between 0 and 4),
 lease_until timestamptz,
 sent_at timestamptz,
 provider_id uuid unique,
 unique (order_id, event),
 foreign key (order_id, event) references drop_private.customer_mail_previews(order_id, event) on delete cascade
);

create table drop_private.customer_mail_attempts (
 queue_id uuid not null references drop_private.customer_mail_queue(id) on delete cascade,
 attempt integer not null,
 started_at timestamptz not null,
 finished_at timestamptz,
 outcome text not null default 'sending' check (outcome in ('sending','sent','retry','failed','interrupted')),
 error_code text,
 primary key (queue_id, attempt)
);

alter table drop_private.customer_mail_queue enable row level security;
alter table drop_private.customer_mail_attempts enable row level security;
revoke all on drop_private.customer_mail_queue, drop_private.customer_mail_attempts from public, anon, authenticated;
grant select on drop_private.customer_mail_queue, drop_private.customer_mail_attempts to authenticated;
create policy admin_read_mail_queue on drop_private.customer_mail_queue
 for select to authenticated using ((select drop_private.drop_is_admin()));
create policy admin_read_mail_attempts on drop_private.customer_mail_attempts
 for select to authenticated using ((select drop_private.drop_is_admin()));

grant usage on schema drop_private to service_role;
grant select on drop_private.customer_mail_previews to service_role;
grant select (id, store_id) on public.orders to service_role;
grant select, insert, update on drop_private.customer_mail_queue, drop_private.customer_mail_attempts to service_role;

create function public.drop_enqueue_customer_mail(p_order_id uuid, p_event text, p_sender_address text)
returns boolean language sql security invoker set search_path = ''
as $$
 with added as (
  insert into drop_private.customer_mail_queue(order_id, store_id, event, recipient, sender, subject, body)
  select m.order_id, o.store_id, m.event, 'akcesoriapro@gmail.com',
   regexp_replace(m.sender_name, '[^[:alnum:] ._-]', '', 'g') || ' <' || p_sender_address || '>',
   '[TEST] ' || m.subject, 'Wiadomość testowa z Drop Admin.' || E'\n\n' || m.body
  from drop_private.customer_mail_previews m
  join public.orders o on o.id = m.order_id
  where m.order_id = p_order_id and m.event = p_event
  on conflict (order_id, event) do nothing returning id
 )
 select exists(select 1 from added) or exists (
  select 1 from drop_private.customer_mail_previews where order_id = p_order_id and event = p_event
 )
$$;

create function public.drop_claim_customer_mail(p_order_id uuid, p_event text)
returns table(id uuid, recipient text, sender text, subject text, body text, attempt integer)
language plpgsql security invoker set search_path = ''
as $$
declare
 job drop_private.customer_mail_queue%rowtype;
 ts timestamptz := clock_timestamp();
begin
 select q.* into job
 from drop_private.customer_mail_queue q
 where q.order_id = p_order_id and q.event = p_event
 and ((q.status in ('queued','retry') and q.next_attempt_at <= ts)
      or (q.status = 'sending' and q.lease_until <= ts))
 for update skip locked;
 if not found then return; end if;

 if job.status = 'sending' then
  update drop_private.customer_mail_attempts a
  set finished_at = ts, outcome = 'interrupted', error_code = 'lease_expired'
  where a.queue_id = job.id and a.attempt = job.attempts;
 end if;

 -- Resend retains idempotency keys for 24 hours. Never retry close to expiry.
 if job.attempts >= 4 or job.first_attempt_at + interval '23 hours' <= ts then
  update drop_private.customer_mail_queue q set status = 'failed', lease_until = null where q.id = job.id;
  return;
 end if;

 update drop_private.customer_mail_queue q
 set status = 'sending', attempts = q.attempts + 1,
  first_attempt_at = coalesce(q.first_attempt_at, ts), lease_until = ts + interval '90 seconds'
 where q.id = job.id;
 insert into drop_private.customer_mail_attempts(queue_id, attempt, started_at)
 values (job.id, job.attempts + 1, ts);
 return query select job.id, job.recipient, job.sender, job.subject, job.body, job.attempts + 1;
end
$$;

create function public.drop_finish_customer_mail(p_id uuid, p_attempt integer, p_provider_id uuid,
 p_retry boolean, p_error_code text, p_retry_after integer)
returns boolean language plpgsql security invoker set search_path = ''
as $$
declare
 job drop_private.customer_mail_queue%rowtype;
 ts timestamptz := clock_timestamp();
 next_status text := 'failed';
 next_time timestamptz;
begin
 select * into job from drop_private.customer_mail_queue
 where id = p_id and status = 'sending' and attempts = p_attempt for update;
 if not found then return false; end if;

 next_time := ts + make_interval(secs => greatest(
  (array[15,60,300,300])[job.attempts], least(3600, p_retry_after)));
 if p_provider_id is not null then
  next_status := 'sent';
 elsif p_retry and job.attempts < 4 and next_time < job.first_attempt_at + interval '23 hours' then
  next_status := 'retry';
 end if;

 update drop_private.customer_mail_queue
 set status = next_status, lease_until = null, next_attempt_at = next_time,
  provider_id = p_provider_id, sent_at = case when p_provider_id is not null then ts end
 where id = p_id;
 update drop_private.customer_mail_attempts
 set finished_at = ts, outcome = next_status, error_code = p_error_code
 where queue_id = p_id and attempt = p_attempt;
 return true;
end
$$;

revoke all on function public.drop_enqueue_customer_mail(uuid,text,text),
 public.drop_claim_customer_mail(uuid,text),
 public.drop_finish_customer_mail(uuid,integer,uuid,boolean,text,integer) from public, anon, authenticated;
grant execute on function public.drop_enqueue_customer_mail(uuid,text,text),
 public.drop_claim_customer_mail(uuid,text),
 public.drop_finish_customer_mail(uuid,integer,uuid,boolean,text,integer) to service_role;

create function public.drop_order_mail_history(p_order_id uuid)
returns table(event text, recipient text, status text, queued_at timestamptz,
 next_check_at timestamptz, sent_at timestamptz, attempts jsonb)
language sql stable security invoker set search_path = ''
as $$
 select q.event, q.recipient, q.status, q.queued_at,
  case q.status when 'sending' then q.lease_until when 'retry' then q.next_attempt_at when 'queued' then q.next_attempt_at end,
  q.sent_at,
  coalesce((select jsonb_agg(jsonb_build_object(
   'attempt', a.attempt, 'started_at', a.started_at, 'finished_at', a.finished_at,
   'outcome', a.outcome, 'error_code', a.error_code) order by a.attempt)
   from drop_private.customer_mail_attempts a where a.queue_id = q.id), '[]'::jsonb)
 from drop_private.customer_mail_queue q where q.order_id = p_order_id
$$;
revoke all on function public.drop_order_mail_history(uuid) from public, anon;
grant execute on function public.drop_order_mail_history(uuid) to authenticated;
