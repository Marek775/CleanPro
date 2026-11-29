-- Synthetic invoices and orders only. Everything rolls back.
begin;
select set_config('drop.dispatch_admin',gen_random_uuid()::text,true),
 set_config('drop.dispatch_pending',gen_random_uuid()::text,true),
 set_config('drop.dispatch_missing',gen_random_uuid()::text,true),
 set_config('drop.dispatch_ready',gen_random_uuid()::text,true),
 set_config('drop.dispatch_new',gen_random_uuid()::text,true);
insert into auth.users(id) values(current_setting('drop.dispatch_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.dispatch_admin')::uuid);

insert into public.orders(id,store_id,total_grosz,payment_status,fulfillment_status,
 checkout_delivery,shipping_source,shipping_carrier,tracking_number,supplier_reference)
values
 (current_setting('drop.dispatch_pending')::uuid,'cleanpro',10000,'pending','processing','courier','self','Test','TRACK-1',null),
 (current_setting('drop.dispatch_missing')::uuid,'gardenpro',10000,'paid','processing','courier','supplier','Test','TRACK-2',null),
 (current_setting('drop.dispatch_ready')::uuid,'gardenpro',10000,'paid','processing','locker','self','Test','TRACK-3',null),
 (current_setting('drop.dispatch_new')::uuid,'gardenpro',10000,'pending','new','courier',null,null,null,null);
insert into drop_private.delivery_details(order_id,recipient) values
 (current_setting('drop.dispatch_pending')::uuid,
 '{"name":"Test","email":"test@example.invalid","phone":"000000000","street":"Testowa 1","postalCode":"00-001","city":"Test"}'),
 (current_setting('drop.dispatch_ready')::uuid,
 '{"name":"Test","email":"test@example.invalid","phone":"000000000","lockerCode":"TEST01"}');

select set_config('request.jwt.claim.sub',current_setting('drop.dispatch_admin'),true);
set local role authenticated;
do $$
declare
 pending uuid := current_setting('drop.dispatch_pending')::uuid;
 incomplete uuid := current_setting('drop.dispatch_missing')::uuid;
 ready uuid := current_setting('drop.dispatch_ready')::uuid;
 target uuid;
 queue jsonb := public.drop_dispatch_work_queue('gardenpro',0,0,0,0);
begin
 if public.drop_shipping_readiness(pending) is distinct from array['payment_pending']
  or public.drop_shipping_readiness(incomplete) is distinct from array['recipient','supplier']
  or public.drop_shipping_readiness(ready) is distinct from array[]::text[]
  or not exists(select from jsonb_array_elements(queue->0->'orders') a
   where a->>'order_id'=current_setting('drop.dispatch_new') and a->'missing' @> '["payment_pending","recipient"]')
  or not exists(select from jsonb_array_elements(queue->1->'orders') a where a->>'order_id'=incomplete::text)
  or not exists(select from jsonb_array_elements(queue->2->'orders') a where a->>'order_id'=ready::text)
  or exists(select from jsonb_array_elements(queue->1->'orders') a where a->>'order_id'=pending::text) then
   raise exception 'Dispatch readiness data or store filter incorrect';
 end if;
 foreach target in array array[pending,incomplete] loop
  begin
   perform public.drop_update_fulfillment(target,'shipped');
   raise exception 'Blocked shipment accepted';
  exception when sqlstate 'PT409' then null;
  end;
  if exists(select from public.drop_get_fulfillment_history(target)) then
   raise exception 'Rejected shipment produced an audit entry';
  end if;
 end loop;
 perform public.drop_update_fulfillment(ready,'shipped');
 if not exists(select from public.orders where id=ready and fulfillment_status='shipped')
  or exists(select from jsonb_array_elements(public.drop_dispatch_work_queue('gardenpro',0,0,0,0)->2->'orders') a
    where a->>'order_id'=ready::text) then raise exception 'Ready shipment was not processed'; end if;
end $$;
reset role;

do $$
begin
 begin
  update public.orders set fulfillment_status='shipped' where id=current_setting('drop.dispatch_pending')::uuid;
  raise exception 'Write guard bypassed by direct update';
 exception when sqlstate 'PT409' then null;
 end;
end $$;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if public.drop_dispatch_work_queue(null,0,0,0,0) <> '[]'::jsonb
 or public.drop_shipping_readiness(current_setting('drop.dispatch_pending')::uuid) is not null then
  raise exception 'Non-admin can see dispatch data';
 end if;
end $$;
reset role;
select 'Shipping readiness, dispatch guard, queue and permissions passed' as result;
rollback;
