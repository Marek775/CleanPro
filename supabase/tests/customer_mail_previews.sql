-- Checkout, shipment and admin permissions. All fixtures roll back.
begin;
select set_config('drop.mail_admin',gen_random_uuid()::text,true),
 set_config('drop.mail_source',gen_random_uuid()::text,true),
 set_config('drop.mail_garden_secret',md5(gen_random_uuid()::text)||md5(gen_random_uuid()::text),true);
insert into auth.users(id) values(current_setting('drop.mail_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.mail_admin')::uuid);
insert into drop_checkout_private.garden_checkout_credential(secret_digest)
values(sha256(convert_to(current_setting('drop.mail_garden_secret'),'UTF8')))
on conflict(singleton) do update set secret_digest=excluded.secret_digest;

set local role service_role;
do $$
declare
 source uuid := current_setting('drop.mail_source')::uuid;
 items jsonb := '[{"sku":"basic","quantity":1}]';
 recipient jsonb := '{"name":"Odbiorca testowy","email":"clean-test@example.invalid","phone":"000000000","lockerCode":"TEST01"}';
 receipt jsonb;
begin
 receipt := public.drop_create_cleanpro_test_order_with_delivery(source,items,'locker','transfer',null,19900,recipient);
 if receipt is distinct from public.drop_create_cleanpro_test_order_with_delivery(
  source,items,'locker','transfer',null,19900,recipient) then raise exception 'Checkout retry changed order'; end if;
 perform set_config('drop.mail_clean_order',receipt->>'orderId',true);
end $$;
reset role;

set local role anon;
do $$
declare
 source uuid := current_setting('drop.mail_source')::uuid;
 secret text := current_setting('drop.mail_garden_secret');
 cart jsonb := '[{"sku":"gp-5","quantity":1}]';
 receipt jsonb;
begin
 receipt := public.drop_garden_test_checkout(secret,source,cart,12900);
 if receipt is distinct from public.drop_garden_test_checkout(secret,source,cart,12900) then
  raise exception 'GardenPro retry changed order';
 end if;
 perform set_config('drop.mail_garden_order',receipt->>'orderId',true);
end $$;
reset role;

update public.orders set payment_status='paid'
where id in (current_setting('drop.mail_clean_order')::uuid,current_setting('drop.mail_garden_order')::uuid);

select set_config('request.jwt.claim.sub',current_setting('drop.mail_admin'),true);
set local role authenticated;
do $$
declare
 clean uuid := current_setting('drop.mail_clean_order')::uuid;
 garden uuid := current_setting('drop.mail_garden_order')::uuid;
 source text := current_setting('drop.mail_source');
 target uuid;
begin
 if (select count(*) from public.drop_order_mail_previews(clean))<>1
 or (select count(*) from public.drop_order_mail_previews(garden))<>1
 or not exists(select from public.drop_order_mail_previews(clean)
  where event='order_recorded' and sender_name='CleanPro' and recipient_email='clean-test@example.invalid'
  and subject like '%'||source||'%' and body like '%CleanPro Basic × 1%'
  and body like '%199,00 zł%' and body like '%Oczekujemy na potwierdzenie płatności.%')
 or not exists(select from public.drop_order_mail_previews(garden)
  where event='order_recorded' and sender_name='GardenPro' and recipient_email='gardenpro@example.invalid'
  and subject like '%'||source||'%' and body like '%Zraszacz%' and body like '%129,00 zł%') then
   raise exception 'Wrong sender, recipient, amount or order snapshot';
 end if;
 foreach target in array array[clean,garden] loop
  perform public.drop_update_fulfillment(target,'processing');
  begin
   perform public.drop_update_fulfillment(target,'shipped');
   raise exception 'Incomplete dispatch accepted';
  exception when sqlstate 'PT409' then null;
  end;
  if (select count(*) from public.drop_order_mail_previews(target))<>1 then
   raise exception 'Failed dispatch created a preview';
  end if;
  perform public.drop_save_shipping(target,0,'self','InPost','TEST-TRACK',null);
  perform public.drop_update_fulfillment(target,'shipped');
  begin
   perform public.drop_update_fulfillment(target,'shipped');
   raise exception 'Unexpected duplicate dispatch';
  exception when sqlstate 'PT409' then null;
  end;
  perform public.drop_update_fulfillment(target,'delivered');
  if (select count(*) from public.drop_order_mail_previews(target))<>2
  or not exists(select from public.drop_order_mail_previews(target)
   where event='shipment_dispatched' and body like '%TEST-TRACK%' and body like '%https://inpost.pl/sledzenie-przesylek%') then
   raise exception 'Incorrect dispatch preview history';
  end if;
 end loop;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if exists(select from public.drop_order_mail_previews(current_setting('drop.mail_clean_order')::uuid))
 or exists(select from drop_private.customer_mail_previews) then
  raise exception 'Mail previews exposed to non-admin';
 end if;
end $$;
reset role;
do $$
begin
 if has_function_privilege('anon','public.drop_order_mail_previews(uuid)','EXECUTE')
 or has_table_privilege('authenticated','drop_private.customer_mail_previews','INSERT')
 or has_function_privilege('authenticated','drop_private.capture_customer_mail(uuid,text,text)','EXECUTE') then
  raise exception 'Unsafe mail preview privileges';
 end if;
end $$;
select 'Customer mail previews, two stores, retries and permissions passed' as result;
rollback;
