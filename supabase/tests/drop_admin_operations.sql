-- Test fixtures are synthetic and the transaction is rolled back.
begin;
select set_config('drop.test_admin',gen_random_uuid()::text,true),
 set_config('drop.test_admin_two',gen_random_uuid()::text,true),
 set_config('drop.test_order',gen_random_uuid()::text,true);
insert into auth.users(id) values (current_setting('drop.test_admin')::uuid),
 (current_setting('drop.test_admin_two')::uuid);
insert into drop_private.admins(user_id) values (current_setting('drop.test_admin')::uuid),
 (current_setting('drop.test_admin_two')::uuid);
insert into public.orders(id,store_id,total_grosz,payment_status,checkout_delivery)
 values(current_setting('drop.test_order')::uuid,'gardenpro',20000,'paid','courier');
insert into drop_private.delivery_details(order_id,recipient)
 values(current_setting('drop.test_order')::uuid,'{"name":"Test","email":"test@example.invalid","phone":"000000000","street":"Testowa 1","postalCode":"00-001","city":"Miasto Testowe"}');

select set_config('request.jwt.claim.sub',current_setting('drop.test_admin'),true);
set local role authenticated;
do $$
declare
 target uuid := current_setting('drop.test_order')::uuid;
 store text := 'gardenpro';
 supplier uuid := gen_random_uuid();
 ticket uuid := gen_random_uuid();
 complaint uuid := gen_random_uuid();
 sku text := gen_random_uuid()::text;
 data jsonb;
 args jsonb;
 start_totals jsonb;
 alert bigint;
 phase text;
begin
 if not exists(select from public.drop_search_orders(left(target::text,16)) where id=target)
  or exists(select from public.drop_search_orders('%')) then
  raise exception 'Order search does not respect search terms';
 end if;
 args := jsonb_build_object('id',gen_random_uuid(),'order_id',target,'body','Notatka testowa');
 perform public.drop_save_operation('note',args);
 perform public.drop_save_operation('note',args);
 begin
  perform public.drop_save_operation('note',args || '{"body":"Zmieniona treść"}');
  raise exception 'Conflicting retry accepted';
 exception when sqlstate 'PT409' then null;
 end;
 begin
  perform public.drop_save_operation('case_open',jsonb_build_object('id',ticket,'order_id',target,'kind','return','body','Test'));
  raise exception 'Pre-shipping case accepted';
 exception when sqlstate 'PT409' then null;
 end;
 perform public.drop_update_fulfillment(target,'processing');
 begin
  perform public.drop_update_fulfillment(target,'shipped');
  raise exception 'GardenPro dispatched without tracking';
 exception when sqlstate 'PT409' then null;
 end;
 perform public.drop_save_shipping(target,0,'self','DPD','GARDEN-TEST',null);
 perform public.drop_update_fulfillment(target,'shipped');
 perform public.drop_update_fulfillment(target,'delivered');
 if (select count(*) from public.drop_get_fulfillment_history(target)) <> 3 or
  (select count(*) from public.drop_get_shipping_history(target)) <> 1 then
  raise exception 'Missing order or shipping audit entries';
 end if;

 perform public.drop_save_operation('case_open',jsonb_build_object('id',ticket,'order_id',target,'kind','return','body','Test'));
 perform public.drop_save_operation('case_open',jsonb_build_object('id',complaint,'order_id',target,'kind','complaint','body','Test'));
 begin
  perform public.drop_save_operation('case_status',jsonb_build_object('id',ticket,'status','accepted','body','Test'));
  raise exception 'Review was skipped';
 exception when sqlstate 'PT409' then null;
 end;
 foreach phase in array array['review','accepted','closed'] loop
  perform public.drop_save_operation('case_status',jsonb_build_object('id',ticket,'status',phase,'body','Decyzja testowa'));
 end loop;

 perform public.drop_save_operation('supplier',jsonb_build_object('id',supplier,'store_id',store,'name',sku));
 begin
  perform public.drop_save_operation('inventory',jsonb_build_object('id',gen_random_uuid(),'store_id','cleanpro',
   'sku',sku,'name','Towar testowy','supplier_id',supplier,'threshold',2));
  raise exception 'Cross-store supplier accepted';
 exception when sqlstate 'PT422' then null;
 end;
 perform public.drop_save_operation('inventory',jsonb_build_object('id',gen_random_uuid(),'store_id',store,
  'sku',sku,'name','Towar testowy','supplier_id',supplier,'threshold',2));
 args := jsonb_build_object('id',gen_random_uuid(),'store_id',store,'sku',sku,'body','Przyjęcie testowe','delta',5);
 perform public.drop_save_operation('stock',args);
 perform public.drop_save_operation('stock',args);
 perform public.drop_save_operation('stock',args || jsonb_build_object('id',gen_random_uuid(),'delta',-4));
 begin
  perform public.drop_save_operation('stock',args || jsonb_build_object('id',gen_random_uuid(),'delta',-2));
  raise exception 'Negative stock accepted';
 exception when sqlstate 'PT409' then null;
 end;

 start_totals := public.drop_profitability(store);
 args := jsonb_build_object('id',gen_random_uuid(),'order_id',target,'kind','product','body','Koszt testowy','amount_grosz',6000);
 perform public.drop_save_operation('finance',args);
 perform public.drop_save_operation('finance',args);
 perform public.drop_save_operation('finance',args || jsonb_build_object('id',gen_random_uuid(),'kind','refund','amount_grosz',2000));
 begin
  perform public.drop_save_operation('finance',args || jsonb_build_object('id',gen_random_uuid(),'kind','refund','amount_grosz',18001));
  raise exception 'Excess refund accepted';
 exception when sqlstate 'PT409' then null;
 end;
 data := public.drop_profitability(store);
 if (data->>'margin_grosz')::bigint-(start_totals->>'margin_grosz')::bigint <> -8000
  or (data->>'costs_grosz')::bigint-(start_totals->>'costs_grosz')::bigint <> 6000 then
  raise exception 'Incorrect margin or repeated financial entry';
 end if;
 data := public.drop_order_operations(target);
 if jsonb_array_length(data->'notes') <> 1 or jsonb_array_length(data->'cases') <> 2 or
  not jsonb_path_exists(data,'$.cases[*] ? (@.status == "closed" && @.history.size() == 3)') or
  jsonb_array_length(data->'finance') <> 2 then
  raise exception 'Operational audit is incomplete';
 end if;

 data := public.drop_store_operations(store);
 if public.drop_store_operations('cleanpro') @> jsonb_build_object('inventory',jsonb_build_array(jsonb_build_object('sku',sku)))
  or not data @> jsonb_build_object('inventory',jsonb_build_array(jsonb_build_object('sku',sku,'available',1))) or
  (select count(*) from jsonb_array_elements(data->'notifications') n where n->>'order_id'=target::text) <> 9 then
  raise exception 'Wrong warehouse scope, balance or order notifications';
 end if;
 select (n->>'id')::bigint into strict alert from jsonb_array_elements(data->'notifications') n
  where n->>'kind'='stock' and n->>'detail'=sku;
 perform public.drop_save_operation('notification_read',jsonb_build_object('notification_id',alert));
 perform public.drop_save_operation('notification_read',jsonb_build_object('notification_id',alert));
 if not public.drop_store_operations(store) @>
  jsonb_build_object('notifications',jsonb_build_array(jsonb_build_object('id',alert,'read',true))) then
  raise exception 'Read marker missing';
 end if;
 perform set_config('drop.test_alert',alert::text,true);
end $$;
reset role;

select set_config('request.jwt.claim.sub',current_setting('drop.test_admin_two'),true);
set local role authenticated;
do $$
begin
 if public.drop_store_operations('gardenpro') @> jsonb_build_object('notifications',
  jsonb_build_array(jsonb_build_object('id',current_setting('drop.test_alert')::bigint,'read',true))) then
  raise exception 'Read marker leaked to another admin';
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if exists(select from public.drop_search_orders(left(current_setting('drop.test_order'),16)))
  or public.drop_order_operations(current_setting('drop.test_order')::uuid) is not null
  or public.drop_store_operations('gardenpro') is not null or public.drop_profitability('gardenpro') is not null then
  raise exception 'Non-admin can read operations';
 end if;
 begin
  perform public.drop_save_operation('note','{"id":"invalid"}');
  raise exception 'Non-admin can write operations';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;

do $$
begin
 if has_function_privilege('anon','public.drop_save_operation(text,jsonb)','EXECUTE') or
  has_function_privilege('anon','public.drop_order_operations(uuid)','EXECUTE') or
  has_table_privilege('authenticated','drop_private.order_financial_entries','INSERT') then
  raise exception 'Unsafe grant';
 end if;
end $$;
select 'Drop Admin operations passed' as result;
rollback;
