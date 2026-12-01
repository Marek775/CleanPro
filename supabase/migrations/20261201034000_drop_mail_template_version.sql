-- Preserve existing queue snapshots; new entries use HTML 2.1.
lock table drop_private.customer_mail_queue in access exclusive mode;
do $$ begin if exists(select 1 from drop_private.customer_mail_queue where status <> 'sent') then raise exception 'Queue not drained'; end if; end $$;
alter table drop_private.customer_mail_queue add column template_version integer not null default 2 check(template_version in (2,3));
alter table drop_private.customer_mail_queue alter column template_version set default 3;
drop function public.drop_claim_customer_mail(uuid,text);
CREATE OR REPLACE FUNCTION public.drop_claim_customer_mail(p_order_id uuid, p_event text)
 RETURNS TABLE(id uuid, recipient text, sender text, subject text, body text, attempt integer, template_version integer)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 return query select job.id, job.recipient, job.sender, job.subject, job.body, job.attempts + 1, job.template_version;
end
$function$
;
revoke all on function public.drop_claim_customer_mail(uuid,text) from public,anon,authenticated;
grant execute on function public.drop_claim_customer_mail(uuid,text) to service_role;
