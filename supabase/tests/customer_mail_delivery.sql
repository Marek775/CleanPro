-- Exercises the Preview delivery queue without calling Resend or retaining fixtures.
begin;

select set_config('drop.delivery_admin', gen_random_uuid()::text, true);
select set_config('drop.delivery_clean', gen_random_uuid()::text, true);
select set_config('drop.delivery_garden', gen_random_uuid()::text, true);
insert into auth.users(id) values (current_setting('drop.delivery_admin')::uuid);
insert into drop_private.admins(user_id) values (current_setting('drop.delivery_admin')::uuid);
insert into public.orders(id, store_id, total_grosz) values
 (current_setting('drop.delivery_clean')::uuid, 'cleanpro', 25400),
 (current_setting('drop.delivery_garden')::uuid, 'gardenpro', 12900);
insert into drop_private.customer_mail_previews(order_id,event,sender_name,recipient_email,subject,body) values
 (current_setting('drop.delivery_clean')::uuid,'order_recorded','CleanPro','clean@example.invalid','Zamówienie','254,00 zł'),
 (current_setting('drop.delivery_clean')::uuid,'shipment_dispatched','CleanPro','clean@example.invalid','Paczka','TEST-TRACK'),
 (current_setting('drop.delivery_garden')::uuid,'order_recorded','GardenPro','garden@example.invalid','Zamówienie','129,00 zł');

set local role service_role;
do $$
declare
 clean uuid := current_setting('drop.delivery_clean')::uuid;
 garden uuid := current_setting('drop.delivery_garden')::uuid;
 sender_address text := 'onboarding@resend.dev';
 job record;
 retry_job record;
 provider uuid := gen_random_uuid();
begin
 if public.drop_enqueue_customer_mail(garden,'shipment_dispatched',sender_address) then
  raise exception 'Missing draft was queued';
 end if;
 if not public.drop_enqueue_customer_mail(clean,'order_recorded',sender_address)
  or not public.drop_enqueue_customer_mail(clean,'order_recorded','changed@example.invalid')
  or not public.drop_enqueue_customer_mail(clean,'shipment_dispatched',sender_address)
  or not public.drop_enqueue_customer_mail(garden,'order_recorded',sender_address) then
  raise exception 'Enqueue rejected an existing draft';
 end if;
 if (select count(*) from drop_private.customer_mail_queue where order_id in (clean,garden)) <> 3 then
  raise exception 'Event uniqueness or store isolation failed';
 end if;
 if not exists (select from drop_private.customer_mail_queue
  where order_id=garden and store_id='gardenpro' and sender='GardenPro <onboarding@resend.dev>') then
  raise exception 'GardenPro sender lost';
 end if;

 select * into strict job from public.drop_claim_customer_mail(clean,'order_recorded');
 if job.recipient <> 'akcesoriapro@gmail.com' or job.sender <> 'CleanPro <onboarding@resend.dev>'
  or job.attempt <> 1 or job.subject not like '[TEST] %' or job.body not like '%254,00 zł%' then
  raise exception 'Wrong recipient or changed payload';
 end if;
 if exists (select from public.drop_claim_customer_mail(clean,'order_recorded')) then
  raise exception 'A leased message was claimed twice';
 end if;
 if not public.drop_finish_customer_mail(job.id,1,null,true,'send_http_429',30) then
  raise exception 'Retry result was not written';
 end if;
 if exists (select from public.drop_claim_customer_mail(clean,'order_recorded')) then
  raise exception 'Backoff was ignored';
 end if;
 update drop_private.customer_mail_queue set next_attempt_at = now() where id=job.id;
 select * into strict retry_job from public.drop_claim_customer_mail(clean,'order_recorded');
 if retry_job.id <> job.id or retry_job.attempt <> 2 then
  raise exception 'Retry changed the idempotency key';
 end if;

 update drop_private.customer_mail_queue set lease_until=now() where id=job.id;
 select * into strict retry_job from public.drop_claim_customer_mail(clean,'order_recorded');
 if retry_job.attempt <> 3 or public.drop_finish_customer_mail(job.id,2,provider,false,null,0) then
  raise exception 'Stale worker completed a newer attempt';
 end if;
 if not public.drop_finish_customer_mail(job.id,3,provider,false,null,0)
  or exists (select from public.drop_claim_customer_mail(clean,'order_recorded')) then
  raise exception 'Successful message became eligible again';
 end if;

 select * into strict retry_job from public.drop_claim_customer_mail(clean,'shipment_dispatched');
 perform public.drop_finish_customer_mail(retry_job.id,1,null,true,'send_http_503',0);
 update drop_private.customer_mail_queue
 set first_attempt_at=now()-interval '23 hours', next_attempt_at=now() where id=retry_job.id;
 if exists (select from public.drop_claim_customer_mail(clean,'shipment_dispatched')) then
  raise exception 'Expired idempotency window was ignored';
 end if;
 select * into strict retry_job from public.drop_claim_customer_mail(garden,'order_recorded');
 perform public.drop_finish_customer_mail(retry_job.id,1,null,false,'send_http_403',0);
 if exists (select from public.drop_claim_customer_mail(garden,'order_recorded'))
  or public.drop_retry_customer_mail(garden,'order_recorded')
  or public.drop_retry_customer_mail(clean,'order_recorded') then
  raise exception 'A dispatch failure or accepted message was reopened';
 end if;

 -- Simulate a known pre-dispatch failure and verify recovery retains both the id and history.
 update drop_private.customer_mail_attempts set error_code='quota_http_401'
 where queue_id=retry_job.id and attempt=1;
 update drop_private.customer_mail_queue set first_attempt_at=now()-interval '2 days' where id=retry_job.id;
 if not public.drop_retry_customer_mail(garden,'order_recorded')
  or public.drop_retry_customer_mail(garden,'order_recorded') then
  raise exception 'A blocked message must reopen once';
 end if;
 select * into strict job from public.drop_claim_customer_mail(garden,'order_recorded');
 if job.id <> retry_job.id or job.attempt <> 2
  or not exists (select from drop_private.customer_mail_attempts
   where queue_id=job.id and attempt=1 and error_code='quota_http_401') then
  raise exception 'Reopening changed the queued snapshot or attempt history';
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',current_setting('drop.delivery_admin'),true);
set local role authenticated;
do $$
begin
 if not exists (select from public.drop_order_mail_history(current_setting('drop.delivery_clean')::uuid)
  where status='sent' and sent_at is not null and jsonb_array_length(attempts)=3
  and attempts->0->>'outcome'='retry' and attempts->1->>'outcome'='interrupted' and attempts->2->>'outcome'='sent') then
  raise exception 'Admin send history is incomplete';
 end if;
 if has_function_privilege(current_user,'public.drop_enqueue_customer_mail(uuid,text,text)','execute')
  or has_function_privilege(current_user,'public.drop_claim_customer_mail(uuid,text)','execute')
  or has_function_privilege(current_user,'public.drop_retry_customer_mail(uuid,text)','execute')
  or has_function_privilege(current_user,'public.drop_finish_customer_mail(uuid,integer,uuid,boolean,text,integer)','execute') then
  raise exception 'Browser can invoke service-only RPC';
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if exists (select from public.drop_order_mail_history(current_setting('drop.delivery_clean')::uuid)) then
  raise exception 'Non-admin can view send history';
 end if;
end $$;
reset role;
rollback;
