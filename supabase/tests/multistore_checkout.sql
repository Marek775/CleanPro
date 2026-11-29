-- Test fixtures, credentials and orders are rolled back.
begin;
select set_config('drop.multistore_source',gen_random_uuid()::text,true),
 set_config('drop.multistore_secret',md5(gen_random_uuid()::text)||md5(gen_random_uuid()::text),true);
insert into drop_checkout_private.garden_checkout_credential(secret_digest)
values(sha256(convert_to(current_setting('drop.multistore_secret'),'UTF8')))
on conflict (singleton) do update set secret_digest=excluded.secret_digest;
set local role service_role;
select set_config('drop.multistore_clean_order',public.drop_create_cleanpro_test_order(
 current_setting('drop.multistore_source')::uuid,'[{"sku":"basic","quantity":1}]','locker','transfer',null,19900
)->>'orderId',true);
reset role;
set local role anon;
do $$
declare
 source uuid := current_setting('drop.multistore_source')::uuid;
 secret text := current_setting('drop.multistore_secret');
 cart jsonb := '[{"sku":"gp-5","quantity":1}]';
 receipt jsonb;
begin
 begin
  perform public.drop_garden_test_checkout(repeat('a',64),source,cart,12900);
  raise exception 'Invalid credential accepted';
 exception when sqlstate 'PT403' then null;
 end;
 begin
  perform public.drop_garden_test_checkout(secret,source,'[{"sku":"basic","quantity":1}]',19900);
  raise exception 'Cross-store SKU accepted';
 exception when sqlstate 'PT422' then null;
 end;
 begin
  perform public.drop_garden_test_checkout(secret,source,cart,1);
  raise exception 'Client price accepted';
 exception when sqlstate 'PT412' then null;
 end;
 receipt := public.drop_garden_test_checkout(secret,source,cart,12900);
 if receipt is distinct from public.drop_garden_test_checkout(secret,source,cart,12900)
   or receipt->>'sourceOrderNumber'<>source::text or (receipt->>'totalGrosz')::integer<>12900 then
  raise exception 'Retry did not return identical GardenPro receipt';
 end if;
 begin
  perform public.drop_garden_test_checkout(secret,source,'[{"sku":"gp-5","quantity":2}]',25800);
  raise exception 'Conflicting retry accepted';
 exception when sqlstate 'PT409' then null;
 end;
 perform set_config('drop.multistore_garden_order',receipt->>'orderId',true);
end $$;
reset role;

do $$
declare source uuid := current_setting('drop.multistore_source')::uuid;
begin
 if (select count(*) from public.drop_search_orders(source::text)) <> 2
  or (select count(*) from public.orders where source_order_number=source and store_id='gardenpro'
   and id=current_setting('drop.multistore_garden_order')::uuid and total_grosz=12900
   and payment_status='pending' and fulfillment_status='new' and checkout_payment_method is null)<>1
  or (select count(*) from public.orders where source_order_number=source and store_id='cleanpro'
   and id=current_setting('drop.multistore_clean_order')::uuid and total_grosz=19900)<>1 then
  raise exception 'Order isolation or source number search failed';
 end if;
 if has_table_privilege('anon','drop_checkout_private.garden_checkout_credential','SELECT')
  or has_function_privilege('anon','public.drop_create_order(uuid,text,jsonb)','EXECUTE') then
  raise exception 'GardenPro credential grants general checkout privileges';
 end if;
end $$;
select 'multistore checkout, isolation, pricing and idempotency passed' as result;
rollback;
