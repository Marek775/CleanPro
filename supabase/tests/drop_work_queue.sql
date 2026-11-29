-- Synthetic work queue fixtures are rolled back.
begin;
select set_config('drop.queue_admin',gen_random_uuid()::text,true),
 set_config('drop.queue_store',gen_random_uuid()::text,true),
 set_config('drop.queue_other_store',gen_random_uuid()::text,true),
 set_config('drop.queue_shipping',gen_random_uuid()::text,true),
 set_config('drop.queue_undelivered',gen_random_uuid()::text,true);
insert into auth.users(id) values (current_setting('drop.queue_admin')::uuid);
insert into drop_private.admins(user_id) values (current_setting('drop.queue_admin')::uuid);
insert into public.stores(id,name) values
 (current_setting('drop.queue_store'),'Queue test store'),(current_setting('drop.queue_other_store'),'Other test store');
insert into public.orders(store_id,total_grosz,payment_status,created_at)
select current_setting('drop.queue_store'),10000,'paid',now()+n*interval '1 minute'
from generate_series(1,16) n;
insert into public.orders(id,store_id,total_grosz,payment_status,fulfillment_status,shipping_source,shipping_carrier,tracking_number)
values
 (current_setting('drop.queue_shipping')::uuid,current_setting('drop.queue_store'),10000,'paid','processing','supplier','Test','TEST-001'),
 (current_setting('drop.queue_undelivered')::uuid,current_setting('drop.queue_store'),10000,'paid','processing','self','Test','TEST-002'),
 (gen_random_uuid(),current_setting('drop.queue_other_store'),10000,'pending','new',null,null,null);
insert into drop_private.order_cases(id,order_id,kind,status,reason,actor_id)
select gen_random_uuid(),current_setting('drop.queue_undelivered')::uuid,'return',s,'Test',current_setting('drop.queue_admin')::uuid
from unnest(array['open','accepted','rejected','closed']) s;

select set_config('request.jwt.claim.sub',current_setting('drop.queue_admin'),true);
set local role authenticated;
do $$
declare
 shop text := current_setting('drop.queue_store');
 shipping uuid := current_setting('drop.queue_shipping')::uuid;
 tracked uuid := current_setting('drop.queue_undelivered')::uuid;
 result jsonb;
 first_id uuid;
begin
 result := public.drop_work_queue(shop,0,0,0);
 if result#>>'{0,total}' <> '16' or jsonb_array_length(result#>'{0,orders}') <> 15
  or result#>>'{1,total}' <> '1' or result#>>'{1,orders,0,order_id}' <> shipping::text
  or result#>'{1,orders,0,missing}' <> '["supplier"]'::jsonb
  or result#>>'{2,orders,0,order_id}' <> tracked::text or result#>>'{2,orders,0,open_cases}' <> '3'
  or result#>>'{2,total}' <> '1' then
  raise exception 'Wrong queue contents: %',result;
 end if;
 first_id := (result#>>'{0,orders,0,order_id}')::uuid;
 if first_id is distinct from (select id from public.orders where store_id=shop and fulfillment_status='new'
  order by created_at,id limit 1) then raise exception 'Queue is not oldest first'; end if;
 result := public.drop_work_queue(shop,1,0,0);
 if jsonb_array_length(result#>'{0,orders}') <> 1 or result#>>'{0,total}' <> '16'
  or result#>>'{0,orders,0,order_id}' = first_id::text then raise exception 'Queue pagination failed'; end if;
 result := public.drop_work_queue(current_setting('drop.queue_other_store'),0,0,0);
 if result#>>'{0,total}' <> '1' or result#>>'{1,total}' <> '0' or result#>>'{2,total}' <> '0'
  or (public.drop_work_queue(null,0,0,0)#>>'{0,total}')::integer < 17 then
  raise exception 'Queue store isolation failed';
 end if;

 perform public.drop_save_shipping(shipping,0,'supplier','Test','TEST-001','SUP-01');
 perform public.drop_update_fulfillment(first_id,'processing');
 perform public.drop_save_operation('case_status',jsonb_build_object('id',
  (select id from drop_private.order_cases where order_id=tracked and status='accepted'),'status','closed'));
 result := public.drop_work_queue(shop,0,0,0);
 if result#>>'{0,total}' <> '15' or result#>>'{1,total}' <> '1'
  or result#>>'{1,orders,0,order_id}' <> first_id::text
  or result#>'{1,orders,0,missing}' <> '["source","carrier","tracking"]'::jsonb
  or result#>>'{2,orders,0,open_cases}' <> '2' then
  raise exception 'Queue did not reflect saved operations: %',result;
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if public.drop_work_queue(null,0,0,0) <> '[]'::jsonb then
  raise exception 'Non-admin can read the queue';
 end if;
end $$;
reset role;

do $$
begin
 if has_function_privilege('anon','public.drop_work_queue(text,integer,integer,integer)','EXECUTE') then
  raise exception 'Anonymous role can call queue function';
 end if;
end $$;
select 'Drop Admin work queue passed' as result;
rollback;
