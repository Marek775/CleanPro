-- Every claim path respects the store switch, including older Preview clients.
CREATE OR REPLACE FUNCTION drop_private.claim_mail(p_order_id uuid, p_event text, p_allow_v22 boolean, p_sender_address text)
 RETURNS SETOF drop_private.customer_mail_queue
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 job drop_private.customer_mail_queue%rowtype;
 ts timestamptz := clock_timestamp();
begin
 select q.* into job from drop_private.customer_mail_queue q
 where q.order_id=p_order_id and q.event=p_event and (p_allow_v22 or q.template_version<4)
 and (not q.automatic or exists (
  select from drop_private.store_communication c where c.store_id=q.store_id and q.event=any(c.automatic)
 ))
 and ((q.status in ('queued','retry') and q.next_attempt_at<=ts) or (q.status='sending' and q.lease_until<=ts))
 for update skip locked;
 if not found then return; end if;
 if job.status='sending' then
  update drop_private.customer_mail_attempts set finished_at=ts,outcome='interrupted',error_code='lease_expired'
  where queue_id=job.id and attempt=job.attempts;
 end if;
 if job.attempts>=4 or job.first_attempt_at + interval '23 hours' <= ts then
  update drop_private.customer_mail_queue set status='failed',lease_until=null where id=job.id;
  return;
 end if;
 update drop_private.customer_mail_queue q set status='sending',attempts=q.attempts+1,
  first_attempt_at=coalesce(q.first_attempt_at,ts),lease_until=ts+interval '90 seconds',
  sender=case when q.template_version=4 and q.attempts=0 and p_sender_address is not null
   then regexp_replace(q.sender,' <[^<>]*>$','') || ' <' || p_sender_address || '>' else q.sender end
 where q.id=job.id returning q.* into job;
 insert into drop_private.customer_mail_attempts(queue_id,attempt,started_at) values(job.id,job.attempts,ts);
 return next job;
end $function$;

CREATE OR REPLACE FUNCTION public.drop_claim_background_mail(p_sender_address text)
 RETURNS TABLE(id uuid, recipient text, sender text, subject text, body text, attempt integer, template_version integer, template_data jsonb, rendered_html text)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 job record;
 scope record;
begin
 for scope in
  select q.order_id,q.event from drop_private.customer_mail_queue q
  where q.template_version=4
  and ((q.status in ('queued','retry') and q.next_attempt_at<=now()) or (q.status='sending' and q.lease_until<=now()))
  and (not q.automatic or exists (
   select from drop_private.store_communication c where c.store_id=q.store_id and q.event=any(c.automatic)
  ))
  order by q.queued_at,q.id limit 4 for update of q skip locked
 loop
  select * into job from public.drop_claim_customer_mail_v22(scope.order_id,scope.event,p_sender_address);
  if not found then continue; end if;
  update drop_private.customer_mail_attempts a set processor='worker'
  where a.queue_id=job.id and a.attempt=job.attempt;
  return query select job.id,job.recipient,job.sender,job.subject,job.body,job.attempt,job.template_version,job.template_data,job.rendered_html;
  return;
 end loop;
end $function$;

-- Keep compatibility for manual jobs without letting old clients poll automatic mail.
create or replace function public.drop_communication_due()
returns table(order_id uuid,event text)
language sql stable security invoker set search_path = ''
as $$
 select q.order_id,q.event from drop_private.customer_mail_queue q
 where q.template_version=4 and not q.automatic
 and ((q.status in ('queued','retry') and q.next_attempt_at<=now())
  or (q.status='sending' and q.lease_until<=now()))
 order by q.queued_at,q.id limit 1
$$;


-- Provider cancellations are terminal and should appear as delivery failures.
create or replace function public.drop_record_delivery_status(p_id uuid,p_last_event text)
returns void language sql security invoker set search_path = ''
as $$
 update drop_private.customer_mail_queue q
 set delivery_state=case when p_last_event='delivered' then 'delivered'
  when p_last_event in ('bounced','failed','complained','suppressed','canceled') then 'failed'
  when q.sent_at<now()-interval '24 hours' then 'unknown' else 'pending' end,
  delivery_event=coalesce(p_last_event,q.delivery_event),
  delivery_checked_at=clock_timestamp(),
  delivered_at=case when p_last_event='delivered' then clock_timestamp() end,
  next_delivery_check_at=case when
   (p_last_event is null or p_last_event not in ('delivered','bounced','failed','complained','suppressed','canceled'))
   and q.sent_at>=now()-interval '24 hours' then clock_timestamp()+case
    when q.sent_at>now()-interval '10 minutes' then interval '2 minutes'
    when q.sent_at>now()-interval '1 hour' then interval '10 minutes'
    else interval '2 hours' end end
 where q.id=p_id and q.delivery_state='pending'
 and (p_last_event is null or p_last_event in ('sent','queued','scheduled','delivered','delivery_delayed',
  'bounced','failed','complained','suppressed','opened','clicked','canceled'))
$$;
