-- Rollback-only scenarios. No payment or refund events and no provider calls.
begin;
select set_config('drop.bg_admin',gen_random_uuid()::text,true);
select set_config('drop.bg_request',gen_random_uuid()::text,true);
insert into auth.users(id) values(current_setting('drop.bg_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.bg_admin')::uuid);
insert into drop_checkout_private.garden_checkout_credential(secret_digest)
 values(sha256(convert_to(repeat('b',64),'UTF8')))
 on conflict(singleton) do update set secret_digest=excluded.secret_digest;
set local role service_role;
do $$
declare
 source uuid:=current_setting('drop.bg_request')::uuid;
 receipt jsonb;
 retry jsonb;
 recipient jsonb:='{"name":"Test","email":"unused@example.invalid","phone":"500000000","lockerCode":"TEST01"}';
begin
 receipt:=public.drop_create_cleanpro_test_order_with_delivery(source,'[{"sku":"basic","quantity":1}]',
  'locker','cod',null,20400,recipient);
 retry:=public.drop_create_cleanpro_test_order_with_delivery(source,'[{"sku":"basic","quantity":1}]',
  'locker','cod',null,20400,recipient);
 if retry is distinct from receipt then raise exception 'Checkout retry changed receipt'; end if;
 perform set_config('drop.bg_clean',receipt->>'orderId',true);
end $$;
reset role;

select set_config('request.jwt.claim.sub',current_setting('drop.bg_admin'),true);
set local role authenticated;
do $$
declare
 clean uuid:=current_setting('drop.bg_clean')::uuid;
 settings jsonb;
 resolution jsonb;
begin
 perform public.drop_update_fulfillment(clean,'processing');
 perform public.drop_save_shipping(clean,0,'self','InPost','TEST-BACKGROUND',null);
 perform public.drop_update_fulfillment(clean,'shipped');
 perform public.drop_update_fulfillment(clean,'delivered');
 if (select count(*) from public.drop_communication_previews(clean))<>3
  or not exists(select from public.drop_communication_previews(clean) where event='order_delivered'
   and template_data->>'payment'='pending' and template_data->>'render_revision'='2') then
  raise exception 'Missing trigger or changed COD payment';
 end if;
 settings:=public.drop_communication_settings('gardenpro');
 perform public.drop_save_communication('gardenpro',(settings->>'revision')::integer,
  settings || '{"automatic":[]}'::jsonb);
 if jsonb_array_length(public.drop_communication_settings('gardenpro')->'automatic')<>0
  or jsonb_array_length(public.drop_communication_settings('cleanpro')->'automatic')=0 then
  raise exception 'Automation settings leaked across stores';
 end if;
 if has_function_privilege(current_user,'public.drop_claim_background_mail(text)','execute')
  or has_function_privilege(current_user,'public.drop_preview_mail_worker_credentials(text)','execute')
  or has_function_privilege(current_user,'public.drop_configure_preview_mail_worker(text,text)','execute') then
  raise exception 'Browser can access worker credentials or claim mail';
 end if;
end $$;
reset role;

set local role anon;
do $$
declare
 receipt jsonb;
begin
 receipt:=public.drop_garden_test_checkout(repeat('b',64),gen_random_uuid(),'[{"sku":"gp-5","quantity":1}]',12900);
 perform set_config('drop.bg_garden',receipt->>'orderId',true);
end $$;
reset role;

-- Keep unrelated staging jobs outside this scenario. These changes are rolled back.
update drop_private.customer_mail_queue set next_attempt_at=now()+interval '1 day'
 where order_id not in (current_setting('drop.bg_clean')::uuid,current_setting('drop.bg_garden')::uuid)
 and status in ('queued','retry');
update drop_private.customer_mail_queue set next_delivery_check_at=now()+interval '1 day'
 where order_id not in (current_setting('drop.bg_clean')::uuid,current_setting('drop.bg_garden')::uuid)
 and delivery_state='pending';
select set_config('drop.bg_automatic',to_jsonb(automatic)::text,true)
 from drop_private.store_communication where store_id='cleanpro';
update drop_private.store_communication set automatic='{}' where store_id='cleanpro';
set local role service_role;
do $$
begin
 if exists(select from public.drop_claim_customer_mail_v22(current_setting('drop.bg_clean')::uuid,
   'order_recorded','onboarding@resend.dev'))
  or exists(select from public.drop_claim_background_mail('onboarding@resend.dev')) then
  raise exception 'Pausing a store did not block a previously queued job on every claim path';
 end if;
end $$;
reset role;
update drop_private.store_communication set automatic=array(
 select jsonb_array_elements_text(current_setting('drop.bg_automatic')::jsonb)
) where store_id='cleanpro';

set local role service_role;
do $$
declare
 clean uuid:=current_setting('drop.bg_clean')::uuid;
 garden uuid:=current_setting('drop.bg_garden')::uuid;
 first_job record;
 retry_job record;
 check_job record;
 provider uuid:=gen_random_uuid();
begin
 if exists(select from drop_private.customer_mail_queue where order_id=garden)
  or (select count(*) from drop_private.customer_mail_queue where order_id=clean)<>3
  or exists(select from drop_private.customer_mail_queue where order_id=clean and not automatic) then
  raise exception 'Automatic queue duplication or disabled store sent';
 end if;
 select * into strict first_job from public.drop_claim_background_mail('onboarding@resend.dev');
 if first_job.template_version<>4 or first_job.recipient<>'akcesoriapro@gmail.com'
  or not exists(select from drop_private.customer_mail_attempts where queue_id=first_job.id and processor='worker') then
  raise exception 'Background claim violated scope';
 end if;
 if exists(select from public.drop_claim_customer_mail_v22(clean,first_job.template_data->>'event',
  'onboarding@resend.dev')) then raise exception 'Second claimant obtained the same active lease'; end if;
 perform public.drop_freeze_customer_mail_v22(first_job.id,1,'[TEST] Frozen','Text','<p>Text</p>');
 perform public.drop_finish_customer_mail(first_job.id,1,null,true,'send_http_503',0);
 if not exists(select from drop_private.customer_mail_queue where id=first_job.id and status='retry' and next_attempt_at>now()) then
  raise exception 'Transient error did not back off';
 end if;
 update drop_private.customer_mail_queue set next_attempt_at=now()-interval '1 second' where id=first_job.id;
 select * into strict retry_job from public.drop_claim_background_mail('other@example.invalid');
 if retry_job.id<>first_job.id or retry_job.attempt<>2 or retry_job.rendered_html<>'<p>Text</p>'
  or retry_job.sender<>first_job.sender then raise exception 'Retry changed the dispatch snapshot'; end if;
 if public.drop_finish_customer_mail(first_job.id,1,provider,false,null,0) then
  raise exception 'An expired attempt was allowed to overwrite the active lease';
 end if;
 perform public.drop_finish_customer_mail(retry_job.id,2,null,true,'send_http_503',0);
 update drop_private.customer_mail_queue set next_attempt_at=now()-interval '1 second' where id=first_job.id;
 select * into strict retry_job from public.drop_claim_background_mail('onboarding@resend.dev');
 perform public.drop_finish_customer_mail(retry_job.id,3,null,true,'send_http_503',0);
 if not public.drop_retry_customer_mail(clean,first_job.template_data->>'event') then
  raise exception 'Safe manual retry unavailable';
 end if;
 update drop_private.customer_mail_queue set next_attempt_at=now() where id=first_job.id;
 select * into strict retry_job from public.drop_claim_background_mail('onboarding@resend.dev');
 if retry_job.id<>first_job.id or retry_job.attempt<>4 then raise exception 'Wrong manual retry claim'; end if;
 perform public.drop_finish_customer_mail(retry_job.id,4,provider,false,null,0);
 if public.drop_retry_customer_mail(clean,first_job.template_data->>'event')
  or not exists(select from drop_private.customer_mail_queue where id=first_job.id and status='sent' and delivery_state='pending') then
  raise exception 'Acceptance was conflated with delivery or accepted job could be reopened';
 end if;
 update drop_private.customer_mail_queue set next_delivery_check_at=now() where id=first_job.id;
 select * into strict check_job from public.drop_claim_delivery_status();
 if check_job.provider_id<>provider then raise exception 'Wrong delivery lease'; end if;
 perform public.drop_record_delivery_status(check_job.id,'sent');
 if exists(select from drop_private.customer_mail_queue where id=check_job.id and delivered_at is not null) then
  raise exception 'Resend sent event treated as delivered';
 end if;
 perform public.drop_record_delivery_status(check_job.id,'delivered');
 if not exists(select from drop_private.customer_mail_queue where id=check_job.id and delivery_state='delivered' and delivered_at is not null) then
  raise exception 'Resend delivery not recorded';
 end if;
 select * into strict retry_job from public.drop_claim_background_mail('onboarding@resend.dev');
 perform public.drop_finish_customer_mail(retry_job.id,1,gen_random_uuid(),false,null,0);
 perform public.drop_record_delivery_status(retry_job.id,'canceled');
 if not exists(select from drop_private.customer_mail_queue where id=retry_job.id and status='sent'
  and delivery_state='failed' and next_delivery_check_at is null and delivered_at is null)
  or public.drop_retry_customer_mail(clean,retry_job.template_data->>'event') then
  raise exception 'Provider cancellation was not terminal or accepted mail could be resent';
 end if;
end $$;
reset role;

set local role authenticated;
do $$
declare
 clean uuid:=current_setting('drop.bg_clean')::uuid;
 garden uuid:=current_setting('drop.bg_garden')::uuid;
begin
 perform public.drop_update_fulfillment(garden,'cancelled');
 if not exists(select from public.drop_communication_previews(garden) where event='order_cancelled')
  or exists(select from public.drop_communication_history_filtered('gardenpro','order_cancelled',null) where order_id=garden)
  or (select count(*) from public.drop_communication_history_filtered('cleanpro',null,'delivered') where order_id=clean)<>1 then
  raise exception 'Cancellation or filtered history is incorrect';
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if exists(select from public.drop_communication_history_filtered('cleanpro',null,null))
  or exists(select from public.drop_communication_delivery_stats('cleanpro')) then
  raise exception 'Non-admin can inspect mail';
 end if;
end $$;
reset role;
do $$
declare
 cron_token text;
begin
 if not public.drop_configure_preview_mail_worker('re_mock_123456789','onboarding@resend.dev') then
  raise exception 'Vault registration failed';
 end if;
 select decrypted_secret into strict cron_token from vault.decrypted_secrets where name='drop_preview_mail_cron';
 if public.drop_preview_mail_worker_credentials(repeat('0',64)) is not null
  or public.drop_preview_mail_worker_credentials(cron_token)->>'key' is distinct from 're_mock_123456789'
  or not exists(select from cron.job where jobname='drop-preview-mail-worker' and active)
  or not has_function_privilege('postgres','extensions.http(extensions.http_request)','execute')
  or has_schema_privilege('authenticated','vault','usage')
  or has_function_privilege('authenticated','drop_private.wake_preview_mail_worker()','execute') then
  raise exception 'Cron credential or role boundary invalid';
 end if;
end $$;
select 'Offline claims, four triggers, COD, retry, delivery, store switch, filters and RLS passed' as result;
rollback;
