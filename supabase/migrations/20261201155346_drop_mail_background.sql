-- Only for the dedicated Drop Admin Preview project.
create extension if not exists pg_cron;
create extension if not exists http with schema extensions;

alter table drop_private.customer_mail_queue
 add column automatic boolean not null default false,
 add column delivery_state text check (delivery_state in ('pending','delivered','failed','unknown')),
 add column delivery_event text,
 add column delivery_checked_at timestamptz,
 add column delivered_at timestamptz,
 add column next_delivery_check_at timestamptz;
alter table drop_private.customer_mail_attempts
 add column processor text not null default 'admin' check (processor in ('admin','worker'));
create index customer_mail_delivery_due_idx on drop_private.customer_mail_queue(next_delivery_check_at,id)
 where delivery_state='pending';

-- A rendering revision affects only newly captured snapshots.
create function drop_private.set_mail_render_revision()
returns trigger language plpgsql set search_path = ''
as $$
begin
 new.template_data := new.template_data || '{"render_revision":2}'::jsonb;
 return new;
end $$;
revoke all on function drop_private.set_mail_render_revision() from public,anon,authenticated;
create trigger drop_snapshot_revision_v22 before insert on drop_private.customer_mail_previews
 for each row execute function drop_private.set_mail_render_revision();

create or replace function drop_private.auto_enqueue_mail_v22()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if new.recipient_email is not null and exists (select from drop_private.delivery_details d where d.order_id=new.order_id)
 and exists (
  select from public.orders o join drop_private.store_communication c on c.store_id=o.store_id
  where o.id=new.order_id and new.event=any(c.automatic)
 ) then
  perform public.drop_enqueue_customer_mail_v22(new.order_id,new.event,'onboarding@resend.dev');
  update drop_private.customer_mail_queue q set automatic=true
  where q.order_id=new.order_id and q.event=new.event and q.template_version=4 and q.attempts=0;
 end if;
 return new;
end $$;

-- Existing unclaimed HTML 2.2 jobs predate the flag; honor the store switch before dispatch.
update drop_private.customer_mail_queue q set automatic=true
where q.template_version=4 and q.status='queued' and q.attempts=0;

create function drop_private.track_mail_acceptance()
returns trigger language plpgsql set search_path = ''
as $$
begin
 new.delivery_state := 'pending';
 new.next_delivery_check_at := clock_timestamp() + interval '30 seconds';
 return new;
end $$;
revoke all on function drop_private.track_mail_acceptance() from public,anon,authenticated;
create trigger drop_track_mail_acceptance before update of status on drop_private.customer_mail_queue
 for each row when (new.status='sent' and old.status is distinct from new.status and new.provider_id is not null)
 execute function drop_private.track_mail_acceptance();

create function drop_private.mail_background_scope()
returns table(order_id uuid,event text)
language sql stable security invoker set search_path = ''
as $$
 select q.order_id,q.event
 from drop_private.customer_mail_queue q
 where q.template_version=4
 and ((q.status in ('queued','retry') and q.next_attempt_at<=now()) or (q.status='sending' and q.lease_until<=now()))
 and (not q.automatic or exists (
  select from drop_private.store_communication c where c.store_id=q.store_id and q.event=any(c.automatic)
 ))
 order by q.queued_at,q.id limit 1
$$;
revoke all on function drop_private.mail_background_scope() from public,anon,authenticated;
grant execute on function drop_private.mail_background_scope() to service_role;
grant select (automatic) on drop_private.store_communication to service_role;

create function public.drop_claim_background_mail(p_sender_address text)
returns table(id uuid,recipient text,sender text,subject text,body text,attempt integer,template_version integer,template_data jsonb,rendered_html text)
language plpgsql security invoker set search_path = ''
as $$
declare
 job record;
begin
 select j.* into job from drop_private.mail_background_scope() scope
 cross join lateral public.drop_claim_customer_mail_v22(scope.order_id,scope.event,p_sender_address) j;
 if not found then return; end if;
 update drop_private.customer_mail_attempts a set processor='worker'
 where a.queue_id=job.id and a.attempt=job.attempt;
 return query select job.id,job.recipient,job.sender,job.subject,job.body,job.attempt,job.template_version,job.template_data,job.rendered_html;
end $$;
revoke all on function public.drop_claim_background_mail(text) from public,anon,authenticated;
grant execute on function public.drop_claim_background_mail(text) to service_role;

create function public.drop_claim_delivery_status()
returns table(id uuid,provider_id uuid)
language sql security invoker set search_path = ''
as $$
 with due as (
  select q.id from drop_private.customer_mail_queue q
  where q.delivery_state='pending' and q.next_delivery_check_at<=now()
  order by q.next_delivery_check_at,q.id limit 1 for update skip locked
 )
 update drop_private.customer_mail_queue q set next_delivery_check_at=clock_timestamp()+interval '90 seconds'
 from due where q.id=due.id returning q.id,q.provider_id
$$;

create function public.drop_record_delivery_status(p_id uuid,p_last_event text)
returns void language sql security invoker set search_path = ''
as $$
 update drop_private.customer_mail_queue q
 set delivery_state=case when p_last_event='delivered' then 'delivered'
  when p_last_event in ('bounced','failed','complained','suppressed') then 'failed'
  when q.sent_at<now()-interval '24 hours' then 'unknown' else 'pending' end,
  delivery_event=coalesce(p_last_event,q.delivery_event),
  delivery_checked_at=clock_timestamp(),
  delivered_at=case when p_last_event='delivered' then clock_timestamp() end,
  next_delivery_check_at=case when
   (p_last_event is null or p_last_event not in ('delivered','bounced','failed','complained','suppressed'))
   and q.sent_at>=now()-interval '24 hours' then clock_timestamp()+case
    when q.sent_at>now()-interval '10 minutes' then interval '2 minutes'
    when q.sent_at>now()-interval '1 hour' then interval '10 minutes'
    else interval '2 hours' end end
 where q.id=p_id and q.delivery_state='pending'
 and (p_last_event is null or p_last_event in ('sent','queued','scheduled','delivered','delivery_delayed',
  'bounced','failed','complained','suppressed','opened','clicked','canceled'))
$$;
revoke all on function public.drop_claim_delivery_status(),public.drop_record_delivery_status(uuid,text) from public,anon,authenticated;
grant execute on function public.drop_claim_delivery_status(),public.drop_record_delivery_status(uuid,text) to service_role;

-- Leave one of the four attempts for an operator when a transient error exhausts automatic retries.
create or replace function public.drop_finish_customer_mail(p_id uuid, p_attempt integer, p_provider_id uuid,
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
 elsif p_retry and job.attempts < (case when job.template_version=4 then 3 else 4 end) and next_time < job.first_attempt_at + interval '23 hours' then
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

create function drop_private.mail_retry_mode(p_id uuid,p_attempts integer,p_first_attempt_at timestamptz)
returns text language sql stable security invoker set search_path = ''
as $$
 select case
  when p_attempts between 1 and 3 and p_attempts=(
   select count(*) from drop_private.customer_mail_attempts a where a.queue_id=p_id
   and a.finished_at is not null and a.outcome in ('failed','retry')
   and (left(a.error_code,6)='quota_' or a.error_code='snapshot_unavailable')
  ) then 'before_send'
  when p_attempts between 1 and 3 and p_first_attempt_at + interval '23 hours' > now()
   and exists (
    select from drop_private.customer_mail_attempts a where a.queue_id=p_id and a.attempt=p_attempts
    and a.finished_at is not null
    and (a.error_code in ('send_http_429','send_unavailable','send_response_invalid','lease_expired')
     or a.error_code ~ '^send_http_5[0-9]{2}$')
   ) then 'within_window'
 end
$$;
revoke all on function drop_private.mail_retry_mode(uuid,integer,timestamptz) from public,anon;
grant execute on function drop_private.mail_retry_mode(uuid,integer,timestamptz) to authenticated, service_role;

create or replace function public.drop_retry_customer_mail(p_order_id uuid,p_event text)
returns boolean language sql security invoker set search_path = ''
as $$
 with reopened as (
  update drop_private.customer_mail_queue q
  set status='queued',next_attempt_at=clock_timestamp(),automatic=false,
   first_attempt_at=case when drop_private.mail_retry_mode(q.id,q.attempts,q.first_attempt_at)='before_send'
    then null else q.first_attempt_at end
  where q.order_id=p_order_id and q.event=p_event and q.status='failed' and q.provider_id is null
   and drop_private.mail_retry_mode(q.id,q.attempts,q.first_attempt_at) is not null
  returning q.id
 )
 select exists(select from reopened)
$$;

create function public.drop_order_mail_history_with_delivery(p_order_id uuid)
returns table(event text,recipient text,status text,queued_at timestamptz,next_check_at timestamptz,sent_at timestamptz,
 attempts jsonb,delivery_state text,delivery_event text,delivered_at timestamptz,can_retry boolean,processor text)
language sql stable security invoker set search_path = ''
as $$
 select h.*,q.delivery_state,q.delivery_event,q.delivered_at,
 q.status='failed' and q.provider_id is null and drop_private.mail_retry_mode(q.id,q.attempts,q.first_attempt_at) is not null,
 a.processor
 from public.drop_order_mail_history(p_order_id) h
 join drop_private.customer_mail_queue q on q.order_id=p_order_id and q.event=h.event
 left join drop_private.customer_mail_attempts a on a.queue_id=q.id and a.attempt=q.attempts
$$;

create function public.drop_communication_history_filtered(p_store_id text,p_event text,p_status text)
returns table(order_id uuid,order_number text,event text,status text,recipient text,queued_at timestamptz,sent_at timestamptz,
 attempts integer,last_error text,provider_id uuid,template_version integer,can_retry boolean,
 delivery_state text,delivery_event text,delivered_at timestamptz,processor text)
language sql stable security invoker set search_path = ''
as $$
 select q.order_id,o.order_number,q.event,q.status,q.recipient,q.queued_at,q.sent_at,q.attempts,a.error_code,q.provider_id,q.template_version,
  q.status='failed' and q.provider_id is null and drop_private.mail_retry_mode(q.id,q.attempts,q.first_attempt_at) is not null,
  q.delivery_state,q.delivery_event,q.delivered_at,a.processor
 from drop_private.customer_mail_queue q join public.orders o on o.id=q.order_id
 left join drop_private.customer_mail_attempts a on a.queue_id=q.id and a.attempt=q.attempts
 where q.store_id=p_store_id and (p_event is null or q.event=p_event)
 and (p_status is null or q.status=p_status or p_status='delivered' and q.delivery_state='delivered'
  or p_status='delivery_failed' and q.delivery_state='failed'
  or p_status='errors' and (q.status='failed' or q.delivery_state='failed'))
 order by q.queued_at desc,q.id limit 50
$$;

create function public.drop_communication_delivery_stats(p_store_id text)
returns table(event text,total bigint,active bigint,sent bigint,delivered bigint,failed bigint,delivery_failed bigint,stalled bigint)
language sql stable security invoker set search_path = ''
as $$
 select q.event,count(*),count(*) filter(where q.status in ('queued','retry','sending')),
  count(*) filter(where q.status='sent'),count(*) filter(where q.delivery_state='delivered'),
  count(*) filter(where q.status='failed'),count(*) filter(where q.delivery_state='failed'),
  count(*) filter(where q.template_version=4 and q.status in ('queued','retry')
   and q.next_attempt_at<now()-interval '2 minutes' and (not q.automatic or q.event=any(c.automatic)))
 from drop_private.customer_mail_queue q left join drop_private.store_communication c on c.store_id=q.store_id
 where q.store_id=p_store_id group by q.event
$$;
revoke all on function public.drop_order_mail_history_with_delivery(uuid),
 public.drop_communication_history_filtered(text,text,text),public.drop_communication_delivery_stats(text) from public,anon;
grant execute on function public.drop_order_mail_history_with_delivery(uuid),
 public.drop_communication_history_filtered(text,text,text),public.drop_communication_delivery_stats(text) to authenticated;

-- Vercel Preview syncs the existing Resend credential straight into Vault.
-- Neither of these RPCs grants Vault access to an application or browser role.
create function public.drop_configure_preview_mail_worker(p_key text,p_sender text)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
 secret_id uuid;
 settings text;
begin
 if p_key is null or p_key !~ '^re_[A-Za-z0-9_-]{10,250}$' or p_sender is null
  or p_sender !~* '^[a-z0-9._%+-]+@[a-z0-9.-]+[.][a-z]{2,}$' or length(p_sender)>254 then
  return false;
 end if;
 perform pg_advisory_xact_lock(26401101);
 settings := jsonb_build_object('key',p_key,'sender',p_sender)::text;
 select id into secret_id from vault.secrets where name='drop_preview_mail_resend';
 if secret_id is null then
  perform vault.create_secret(settings,'drop_preview_mail_resend','Resend for the dedicated Drop Admin Preview worker');
 elsif not exists(select from vault.decrypted_secrets v where v.id=secret_id and v.decrypted_secret=settings) then
  perform vault.update_secret(secret_id,settings);
 end if;
 if not exists(select from vault.secrets where name='drop_preview_mail_cron') then
  perform vault.create_secret(replace(gen_random_uuid()::text||gen_random_uuid()::text,'-',''),
   'drop_preview_mail_cron','Private request token for Supabase Cron');
 end if;
 return true;
end $$;

create function public.drop_preview_mail_worker_credentials(p_token text)
returns jsonb language sql stable security definer set search_path = ''
as $$
 select s.decrypted_secret::jsonb from vault.decrypted_secrets s
 where s.name='drop_preview_mail_resend' and p_token ~ '^[0-9a-f]{64}$'
 and exists(select from vault.decrypted_secrets a where a.name='drop_preview_mail_cron'
  and sha256(convert_to(a.decrypted_secret,'UTF8'))=sha256(convert_to(p_token,'UTF8')))
$$;
revoke all on function public.drop_configure_preview_mail_worker(text,text),
 public.drop_preview_mail_worker_credentials(text) from public,anon,authenticated;
grant execute on function public.drop_configure_preview_mail_worker(text,text),
 public.drop_preview_mail_worker_credentials(text) to service_role;

create function drop_private.wake_preview_mail_worker()
returns void language plpgsql set search_path = ''
as $$
declare
 token text;
 response_status integer;
begin
 if not exists(select from drop_private.mail_background_scope())
 and not exists(select from drop_private.customer_mail_queue q
  where q.delivery_state='pending' and q.next_delivery_check_at<=now()) then return; end if;
 select decrypted_secret into token from vault.decrypted_secrets where name='drop_preview_mail_cron';
 if token is null then return; end if;
 -- Synchronous HTTPS avoids placing the decrypted authorization header in a shared request table.
 perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS','55000');
 select result.status into response_status from extensions.http(row(
  'POST','https://uxyqmwhnthlgzkfgszav.supabase.co/functions/v1/drop-preview-mail-worker',
  array[extensions.http_header('x-drop-worker-token',token)],'application/json','{}'
 )::extensions.http_request) result;
 if response_status not between 200 and 299 then
  raise exception 'Preview mail worker HTTP %', response_status;
 end if;
end $$;
revoke all on function drop_private.wake_preview_mail_worker() from public,anon,authenticated,service_role;
select cron.schedule('drop-preview-mail-worker','* * * * *','select drop_private.wake_preview_mail_worker();');
