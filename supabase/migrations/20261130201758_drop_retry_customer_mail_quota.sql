-- A manual retry may reopen only jobs whose complete history proves no dispatch was attempted.
create function public.drop_retry_customer_mail(p_order_id uuid, p_event text)
returns boolean language sql security invoker set search_path = ''
as $$
 with reopened as (
  update drop_private.customer_mail_queue q
  set status = 'queued', next_attempt_at = clock_timestamp(), first_attempt_at = null
  where q.order_id = p_order_id and q.event = p_event and q.status = 'failed'
    and q.provider_id is null and q.attempts between 1 and 3
    and q.attempts = (
     select count(*) from drop_private.customer_mail_attempts a
     where a.queue_id = q.id and a.finished_at is not null
      and a.outcome in ('failed','retry') and left(a.error_code, 6) = 'quota_'
    )
  returning q.id
 )
 select exists(select 1 from reopened)
$$;
revoke all on function public.drop_retry_customer_mail(uuid,text) from public, anon, authenticated;
grant execute on function public.drop_retry_customer_mail(uuid,text) to service_role;
