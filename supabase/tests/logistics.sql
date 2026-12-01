-- Logistics fixtures are rolled back. No integrations are called.
begin;
select set_config('drop.log_admin',gen_random_uuid()::text,true),
 set_config('drop.log_clean_supplier',gen_random_uuid()::text,true),
 set_config('drop.log_garden_supplier',gen_random_uuid()::text,true),
 set_config('drop.log_supplier_order',gen_random_uuid()::text,true),
 set_config('drop.log_self_order',gen_random_uuid()::text,true),
 set_config('drop.log_unpaid_order',gen_random_uuid()::text,true);
insert into auth.users(id) values(current_setting('drop.log_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.log_admin')::uuid);
select set_config('request.jwt.claim.sub',current_setting('drop.log_admin'),true);
set local role authenticated;
do $$
declare
 clean_revision integer := (public.drop_store_fulfillment_settings('cleanpro')->>'revision')::integer;
 garden_revision integer := (public.drop_store_fulfillment_settings('gardenpro')->>'revision')::integer;
 clean_supplier uuid := current_setting('drop.log_clean_supplier')::uuid;
 garden_supplier uuid := current_setting('drop.log_garden_supplier')::uuid;
begin
 perform public.drop_save_operation('supplier',jsonb_build_object('id',clean_supplier,'store_id','cleanpro',
  'name','Test CP '||clean_supplier));
 perform public.drop_save_operation('supplier',jsonb_build_object('id',garden_supplier,'store_id','gardenpro',
  'name','Test GP '||garden_supplier));
 begin
  perform public.drop_save_store_logistics('cleanpro',clean_revision,'supplier','InPost',null,null,null,garden_supplier,3);
  raise exception 'Cross-store default supplier accepted';
 exception when sqlstate 'PT422' then null;
 end;
 perform public.drop_save_store_logistics('cleanpro',clean_revision,'supplier','InPost',null,null,null,clean_supplier,1);
 perform public.drop_save_store_logistics('gardenpro',garden_revision,'self','DPD',null,null,null,null,120);
end $$;
reset role;

insert into public.orders(id,store_id,total_grosz,payment_status,fulfillment_status,checkout_delivery,checkout_payment_method,created_at)
values
 (current_setting('drop.log_supplier_order')::uuid,'cleanpro',10000,'pending','new','courier','cod',now()-interval '2 hours'),
 (current_setting('drop.log_self_order')::uuid,'gardenpro',10000,'paid','new','courier',null,now()-interval '2 hours'),
 (current_setting('drop.log_unpaid_order')::uuid,'cleanpro',10000,'pending','new','courier',null,now()-interval '3 days');
insert into drop_private.delivery_details(order_id,recipient)
select id,'{"name":"Test","email":"unused@example.invalid","phone":"500000000","street":"Testowa 1","postalCode":"00-001","city":"Test"}'
from public.orders where id in (current_setting('drop.log_supplier_order')::uuid,
 current_setting('drop.log_self_order')::uuid,current_setting('drop.log_unpaid_order')::uuid);

set local role authenticated;
do $$
declare
 supplied uuid := current_setting('drop.log_supplier_order')::uuid;
 own uuid := current_setting('drop.log_self_order')::uuid;
 unpaid uuid := current_setting('drop.log_unpaid_order')::uuid;
 clean_supplier uuid := current_setting('drop.log_clean_supplier')::uuid;
 garden_supplier uuid := current_setting('drop.log_garden_supplier')::uuid;
 queue jsonb;
 details jsonb;
 revision integer;
begin
 if not exists(select from public.orders where id=supplied and shipping_source='supplier'
  and shipping_supplier_id=clean_supplier and shipping_carrier='InPost' and supplier_handoff_at is null)
 or not exists(select from public.orders where id=own and shipping_source='self'
  and shipping_supplier_id is null and shipping_carrier='DPD') then
  raise exception 'Store defaults were not independently applied';
 end if;

 queue := public.drop_logistics_work_queue('cleanpro',0,0,0,0,0)->0;
 if queue->>'kind'<>'overdue' or not exists(select from jsonb_array_elements(queue->'orders') item
    where item->>'order_id'=supplied::text and item->>'shipping_source'='supplier')
  or exists(select from jsonb_array_elements(queue->'orders') item where item->>'order_id'=unpaid::text) then
  raise exception 'Alert deadline or unpaid filter is incorrect';
 end if;
 if exists(select from jsonb_array_elements(public.drop_logistics_work_queue('gardenpro',0,0,0,0,0)->0->'orders') item
  where item->>'order_id' in (own::text,supplied::text)) then
  raise exception 'Alert ignored the store or deadline';
 end if;

 select shipping_revision into revision from public.orders where id=supplied;
 begin
  perform public.drop_save_order_logistics(supplied,revision,'supplier','InPost','TEST-SUPPLIER','SUP-1',garden_supplier,true);
  raise exception 'Cross-store order assignment accepted';
 exception when sqlstate 'PT422' then null;
 end;
 perform public.drop_update_fulfillment(supplied,'processing');
 perform public.drop_save_order_logistics(supplied,revision,'supplier','InPost','TEST-SUPPLIER','SUP-1',clean_supplier,false);
 if public.drop_shipping_readiness(supplied) is distinct from array['supplier_handoff'] then
  raise exception 'Readiness did not require a recorded handoff';
 end if;
 begin
  perform public.drop_update_fulfillment(supplied,'shipped');
  raise exception 'Supplier order shipped without handoff';
 exception when sqlstate 'PT409' then null;
 end;
 begin
  perform public.drop_save_order_logistics(supplied,revision,'supplier','InPost','TEST-SUPPLIER','SUP-1',clean_supplier,true);
  raise exception 'Stale logistics update accepted';
 exception when sqlstate 'PT409' then null;
 end;
 select shipping_revision into revision from public.orders where id=supplied;
 perform public.drop_save_order_logistics(supplied,revision,'supplier','InPost','TEST-SUPPLIER','SUP-1',clean_supplier,true);
 if public.drop_shipping_readiness(supplied) is distinct from array[]::text[] then
  raise exception 'Complete supplier order was blocked';
 end if;
 details := public.drop_order_logistics(supplied);
 if exists(select from jsonb_array_elements(details->'suppliers') item where item->>'id'=garden_supplier::text)
  or not exists(select from jsonb_array_elements(details->'history') item where item->>'handoff_at' is not null
   and item->>'actor_id'=current_setting('drop.log_admin')) then raise exception 'Supplier isolation or audit history missing'; end if;
 perform public.drop_update_fulfillment(supplied,'shipped');
 if not exists(select from public.drop_get_fulfillment_history(supplied) where new_status='shipped') then
  raise exception 'Logistics status history lost';
 end if;

 select shipping_revision into revision from public.orders where id=own;
 perform public.drop_save_order_logistics(own,revision,'self','DPD','TEST-SELF',null,null,false);
 perform public.drop_update_fulfillment(own,'processing');
 perform public.drop_update_fulfillment(own,'shipped');
 if not exists(select from public.orders where id=own and tracking_number='TEST-SELF' and fulfillment_status='shipped')
  or exists(select from jsonb_array_elements(public.drop_logistics_work_queue('cleanpro',0,0,0,0,0)->0->'orders') item
   where item->>'order_id'=supplied::text) then raise exception 'Self dispatch failed or shipped order still overdue'; end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if public.drop_order_logistics(current_setting('drop.log_supplier_order')::uuid) is not null
  or public.drop_logistics_work_queue(null,0,0,0,0,0)<>'[]'::jsonb then
  raise exception 'Logistics data leaked to a non-admin';
 end if;
 begin
  perform public.drop_save_store_logistics('cleanpro',0,'self','DPD',null,null,null,null,48);
  raise exception 'Non-admin updated logistics';
 exception when sqlstate '42501' then null;
 end;
end $$;
reset role;
select 'Two routes, defaults, supplier isolation, concurrency, alerts, history and permissions passed' as result;
rollback;
