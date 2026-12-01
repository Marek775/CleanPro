-- Uses the real checkout and fulfillment entry points. No provider calls; all fixtures roll back.
begin;
select set_config('drop.c22_admin',gen_random_uuid()::text,true);
select set_config('drop.c22_source',gen_random_uuid()::text,true);
select set_config('drop.c22_garden_secret',repeat('a',64),true);
insert into auth.users(id) values(current_setting('drop.c22_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.c22_admin')::uuid);
insert into drop_checkout_private.garden_checkout_credential(secret_digest)
 values(sha256(convert_to(current_setting('drop.c22_garden_secret'),'UTF8')))
 on conflict(singleton) do update set secret_digest=excluded.secret_digest;

set local role service_role;
do $$
declare
 source_id uuid := current_setting('drop.c22_source')::uuid;
 receipt jsonb;
 retry jsonb;
 recipient jsonb := '{"name":"Test","email":"unused@example.invalid","phone":"000000000","lockerCode":"TEST01"}';
begin
 receipt:=public.drop_create_cleanpro_test_order_with_delivery(source_id,'[{"sku":"basic","quantity":1}]',
  'locker','cod',null,20400,recipient);
 retry:=public.drop_create_cleanpro_test_order_with_delivery(source_id,'[{"sku":"basic","quantity":1}]',
  'locker','cod',null,20400,recipient);
 if receipt is distinct from retry or receipt->>'orderNumber' !~ '^CP-[0-9]{6,}$' then
  raise exception 'CleanPro receipt lost its short number or idempotency';
 end if;
 perform set_config('drop.c22_clean',receipt->>'orderId',true);
end $$;
reset role;

set local role anon;
do $$
declare
 receipt jsonb;
begin
 receipt:=public.drop_garden_test_checkout(current_setting('drop.c22_garden_secret'),
  current_setting('drop.c22_source')::uuid,'[{"sku":"gp-5","quantity":1}]',12900);
 if receipt->>'orderNumber' !~ '^GP-[0-9]{6,}$' then raise exception 'GardenPro short number missing'; end if;
 if has_function_privilege(current_user,'public.drop_communication_due()','execute') then
  raise exception 'Anonymous worker access';
 end if;
 perform set_config('drop.c22_garden',receipt->>'orderId',true);
end $$;
reset role;

update public.orders set payment_status='paid' where id=current_setting('drop.c22_garden')::uuid;
update public.orders set payment_status='refunded' where id=current_setting('drop.c22_garden')::uuid;
-- Repeating the same status must not create another event.
update public.orders set payment_status='refunded' where id=current_setting('drop.c22_garden')::uuid;

select set_config('request.jwt.claim.sub',current_setting('drop.c22_admin'),true);
set local role authenticated;
do $$
declare
 clean uuid := current_setting('drop.c22_clean')::uuid;
 garden uuid := current_setting('drop.c22_garden')::uuid;
 short text;
 settings jsonb;
begin
 if not exists(
  select from jsonb_array_elements(public.drop_dispatch_work_queue_v22('cleanpro',0,0,0,0)) g
  cross join lateral jsonb_array_elements(g->'orders') item
  where item->>'order_id'=clean::text and item->>'order_number' like 'CP-%'
 ) then raise exception 'Work queue did not include the short order number'; end if;
 perform public.drop_update_fulfillment(clean,'processing');
 perform public.drop_save_shipping(clean,0,'self','InPost','TEST-22',null);
 perform public.drop_update_fulfillment(clean,'shipped');
 perform public.drop_update_fulfillment(clean,'delivered');
 perform public.drop_update_fulfillment(garden,'cancelled');

 if (select count(*) from public.drop_communication_previews(clean))<>3
  or (select count(*) from public.drop_order_mail_previews(clean))<>2
  or exists(select from public.drop_communication_previews(clean) where event='payment_confirmed')
  or not exists(select from public.drop_communication_previews(clean) where event='order_delivered'
   and template_data->>'payment'='pending' and template_data->>'method'='cod') then
  raise exception 'COD delivery changed payment or legacy preview shape';
 end if;
 if (select count(*) from public.drop_communication_previews(garden))<>4
  or not exists(select from public.drop_communication_previews(garden)
   where event='order_recorded' and template_data->'brand'->'images'->>'gp-5' like '%zraszacz.jpg') then
  raise exception 'GardenPro events or catalog mapping missing';
 end if;
 if (select count(*) from public.drop_communication_history('cleanpro') where order_id=clean)<>3
  or (select count(*) from public.drop_communication_history('gardenpro') where order_id=garden)<>4
  or exists(select from public.drop_communication_history('cleanpro')
   where order_id=clean and (recipient<>'akcesoriapro@gmail.com' or template_version<>4)) then
  raise exception 'Automatic queue, recipient or store isolation failed';
 end if;
 select order_number into short from public.orders where id=clean;
 if not exists(select from public.drop_search_orders(lower(short)) where id=clean)
  or not exists(select from public.drop_search_orders(current_setting('drop.c22_source')) where id=clean) then
  raise exception 'Short and legacy searches diverged';
 end if;
 settings:=public.drop_communication_settings('cleanpro');
 perform public.drop_save_communication('cleanpro',(settings->>'revision')::integer,
  settings || '{"brand_name":"Zmieniona marka testowa","automatic":[]}'::jsonb);
 if not exists(select from public.drop_communication_examples('cleanpro','order_recorded')
  where order_id=clean and template_data->'brand'->>'name'='CleanPro') then
  raise exception 'Saved branding changed a historical snapshot';
 end if;
 if has_function_privilege(current_user,'public.drop_freeze_customer_mail_v22(uuid,integer,text,text,text)','execute') then
  raise exception 'Browser can modify transport snapshots';
 end if;
end $$;
reset role;

set local role service_role;
do $$
declare
 clean uuid := current_setting('drop.c22_clean')::uuid;
 job record;
 retry record;
 receipt jsonb;
begin
 if exists(select from public.drop_claim_customer_mail(clean,'order_recorded')) then
  raise exception 'Legacy worker can claim HTML 2.2 payload';
 end if;
 select * into strict job from public.drop_claim_customer_mail_v22(clean,'order_recorded','onboarding@resend.dev');
 if job.template_version<>4 or not public.drop_freeze_customer_mail_v22(job.id,job.attempt,'[TEST] Zamówienie','Treść','<p>Treść</p>') then
  raise exception 'Could not freeze HTML 2.2 snapshot';
 end if;
 if public.drop_freeze_customer_mail_v22(job.id,job.attempt,'[TEST] Zmiana','Inna treść','<p>Inna</p>') then
  raise exception 'Frozen content was overwritten';
 end if;
 perform public.drop_finish_customer_mail(job.id,job.attempt,null,true,'send_http_503',0);
 update drop_private.customer_mail_queue set next_attempt_at=now() where id=job.id;
 select * into strict retry from public.drop_claim_customer_mail_v22(clean,'order_recorded','different@example.invalid');
 if retry.id<>job.id or retry.attempt<>2 or retry.rendered_html<>'<p>Treść</p>' or retry.sender<>job.sender then
  raise exception 'Retry changed data, sender, or idempotency key';
 end if;

 receipt:=public.drop_create_cleanpro_test_order_with_delivery(gen_random_uuid(),'[{"sku":"basic","quantity":1}]',
  'locker','transfer',null,19900,'{"name":"Test","email":"unused@example.invalid","phone":"000000000","lockerCode":"TEST01"}');
 if exists(select from drop_private.customer_mail_queue where order_id=(receipt->>'orderId')::uuid) then
  raise exception 'Disabled automation created a job';
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if exists(select from public.drop_communication_history('cleanpro'))
  or exists(select from public.drop_communication_examples('cleanpro','order_recorded'))
  or exists(select from public.drop_communication_stats('cleanpro'))
  or public.drop_communication_settings('cleanpro') is not null then
  raise exception 'Non-admin can view communication data';
 end if;
end $$;
reset role;
select 'HTML 2.2 numbering, six events, COD, settings, snapshots, retries and RLS passed' as result;
rollback;
