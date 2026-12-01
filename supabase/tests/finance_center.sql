-- Rollback-only accounting fixtures. No payment, refund or integration calls.
begin;
select set_config('drop.fin_admin',gen_random_uuid()::text,true),
 set_config('drop.fin_a','fin-'||gen_random_uuid(),true),
 set_config('drop.fin_b','fin-'||gen_random_uuid(),true),
 set_config('drop.fin_o1',gen_random_uuid()::text,true),
 set_config('drop.fin_o2',gen_random_uuid()::text,true),
 set_config('drop.fin_old',gen_random_uuid()::text,true),
 set_config('drop.fin_b_order',gen_random_uuid()::text,true);
insert into auth.users(id) values(current_setting('drop.fin_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.fin_admin')::uuid);
insert into public.stores(id,name) values(current_setting('drop.fin_a'),'Finance A'),(current_setting('drop.fin_b'),'Finance B');
select set_config('request.jwt.claim.sub',current_setting('drop.fin_admin'),true);
set local role authenticated;
select public.drop_finance_write('settings',current_setting('drop.fin_a'),
 '{"revision":0,"currency":"PLN","recognition":"receipt","sales_vat_bp":2300,"marketing_allocation":"revenue"}');
select public.drop_finance_write('settings',current_setting('drop.fin_b'),
 '{"revision":0,"currency":"PLN","recognition":"delivered","sales_vat_bp":0,"marketing_allocation":"none"}');
select public.drop_finance_write('price',current_setting('drop.fin_a'),
 jsonb_build_object('id',gen_random_uuid(),'sku','PRODUCT-XL','gross_grosz',4920,'vat_grosz',920,'certainty','actual'));
reset role;

insert into public.orders(id,store_id,total_grosz,shipping_grosz,discount_grosz,payment_status,fulfillment_status,created_at)
values
 (current_setting('drop.fin_o1')::uuid,current_setting('drop.fin_a'),24600,2000,2000,'pending','delivered',now()-interval '2 days'),
 (current_setting('drop.fin_o2')::uuid,current_setting('drop.fin_a'),22140,0,0,'pending','processing',now()-interval '1 day'),
 (current_setting('drop.fin_old')::uuid,current_setting('drop.fin_a'),12300,0,0,'pending','new',now()-interval '45 days'),
 (current_setting('drop.fin_b_order')::uuid,current_setting('drop.fin_b'),30000,0,0,'pending','delivered',now()-interval '1 day');

insert into public.order_items(order_id,sku,name,quantity,unit_grosz) values
 (current_setting('drop.fin_o1')::uuid,'PRODUCT-XL','Produkt XL',2,12300),
 (current_setting('drop.fin_b_order')::uuid,'PRODUCT-XL','Inny produkt',1,30000);
set local role authenticated;
select public.drop_finance_write('price',current_setting('drop.fin_a'),
 jsonb_build_object('id',gen_random_uuid(),'sku','PRODUCT-XL','gross_grosz',6150,'vat_grosz',1150,'certainty','actual'));
reset role;
insert into public.order_items(order_id,sku,name,quantity,unit_grosz)
values(current_setting('drop.fin_o2')::uuid,'PRODUCT-XL','Produkt XL',1,22140);

set local role authenticated;
do $$
declare
 a text:=current_setting('drop.fin_a');
 b text:=current_setting('drop.fin_b');
 o1 uuid:=current_setting('drop.fin_o1')::uuid;
 o2 uuid:=current_setting('drop.fin_o2')::uuid;
 old_order uuid:=current_setting('drop.fin_old')::uuid;
 b_order uuid:=current_setting('drop.fin_b_order')::uuid;
 day date:=(now() at time zone 'Europe/Warsaw')::date;
 common jsonb:=jsonb_build_object('certainty','actual','description','Fixture','source','manual','incurred_on',day);
 review jsonb:='{"revision":0,"campaign":"Kampania testowa","recognition":"receipt","sales_vat_bp":2300,"reviewed":true}';
 estimate_id uuid:=gen_random_uuid();
 item_id uuid;
 orders jsonb;
 details jsonb;
 report jsonb;
 totals jsonb;
 entry jsonb;
 alloc numeric;
begin
 details:=public.drop_finance_order(o1);
 item_id:=(details#>>'{items,0,id}')::uuid;
 if (details#>>'{items,0,cost,unit_gross_grosz}')::integer<>4920
  or (public.drop_finance_order(o2)#>>'{items,0,cost,unit_gross_grosz}')::integer<>6150
  or public.drop_finance_order(b_order)#>'{items,0,cost}'<>'null'::jsonb then
  raise exception 'Historical SKU snapshot overwritten, missing or leaked across stores';
 end if;

 begin
  perform public.drop_finance_write('entry',b,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o1,
   'kind','delivery','gross_grosz',1230,'vat_grosz',230));
  raise exception 'Cross-store ledger write accepted';
 exception when sqlstate 'PT404' then null;
 end;
 begin
  perform public.drop_finance_write('item',b,jsonb_build_object('item_id',item_id,'gross_grosz',1,'vat_grosz',0));
  raise exception 'Cross-store item write accepted';
 exception when sqlstate 'PT404' then null;
 end;
 begin
  perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o1,
   'kind','product','gross_grosz',1000,'vat_grosz',0));
  raise exception 'Order product cost duplicated item snapshot';
 exception when sqlstate 'PT422' then null;
 end;

 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o1,'kind','receipt','gross_grosz',24600));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o1,'kind','refund','gross_grosz',2460));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o2,'kind','receipt','gross_grosz',22140));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',old_order,'kind','receipt','gross_grosz',12300));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',estimate_id,'order_id',o1,
  'kind','delivery','gross_grosz',1230,'vat_grosz',230,'certainty','estimated'));
 perform public.drop_finance_write('review',a,review||jsonb_build_object('order_id',o1));
 if public.drop_finance_order(o1)#>'{order,contribution}'<>'null'::jsonb
  or (public.drop_finance_order(o1)#>>'{order,known_estimated_net}')::integer<>1000 then
  raise exception 'Estimated cost appeared as confirmed result';
 end if;
 perform public.drop_finance_write('void',a,jsonb_build_object('id',estimate_id,'description','Actual invoice arrived'));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o1,
  'kind','delivery','gross_grosz',2460,'vat_grosz',460));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'order_id',o1,
  'kind','packaging','gross_grosz',1230,'vat_grosz',230));
 if public.drop_finance_order(o1)#>'{order,contribution}'<>'null'::jsonb then
  raise exception 'Cost amendment failed to invalidate review';
 end if;
 perform public.drop_finance_write('review',a,review||jsonb_build_object('order_id',o1,'revision',1));
 perform public.drop_finance_write('review',a,review||jsonb_build_object('order_id',o2));

 entry:=common||jsonb_build_object('id',gen_random_uuid(),'kind','advertising','campaign','Kampania testowa',
  'gross_grosz',2501,'vat_grosz',0,'external_ref','campaign-invoice');
 perform public.drop_finance_import(a,jsonb_build_array(entry));
 perform public.drop_finance_import(a,jsonb_build_array(entry||jsonb_build_object('id',gen_random_uuid())));
 begin
  perform public.drop_finance_import(a,jsonb_build_array(entry||jsonb_build_object('gross_grosz',9999)));
  raise exception 'Changed amount reused import reference';
 exception when sqlstate 'PT409' then null;
 end;
 begin
  perform public.drop_finance_import(a,jsonb_build_array(
   common||jsonb_build_object('id',gen_random_uuid(),'kind','subscription','gross_grosz',9999,'vat_grosz',0,'external_ref','must-roll-back'),
   entry||jsonb_build_object('id',gen_random_uuid(),'gross_grosz',9999)));
  raise exception 'Invalid batch was accepted';
 exception when sqlstate 'PT409' then null;
 end;
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'kind','delivery','gross_grosz',500,'vat_grosz',0));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'kind','subscription','gross_grosz',1000,'vat_grosz',0));
 perform public.drop_finance_write('entry',a,common||jsonb_build_object('id',gen_random_uuid(),'kind','product','gross_grosz',50000,'vat_grosz',0));

 details:=public.drop_finance_order(o1);
 if not details->'order' @> '{"ordered":24600,"shipping_grosz":2000,"discount_grosz":2000,
  "receipts":24600,"refunds":2460,"revenue_gross":22140,"revenue_vat":4140,"revenue_net":18000,
  "known_actual_net":11000,"known_estimated_net":0,"product_margin":10000,"contribution":7000,"gaps":[]}'::jsonb
  or not exists(select from jsonb_array_elements(details->'entries') e where e->>'id'=estimate_id::text
   and e->>'voided_by'=current_setting('drop.fin_admin'))
  or not exists(select from jsonb_array_elements(details->'audit') h where h->>'actor_id'=current_setting('drop.fin_admin'))
  or (select payment_status from public.orders where id=o1)<>'pending' then
  raise exception 'VAT, refund bookkeeping, cost audit or payment-state isolation incorrect';
 end if;

 totals:=public.drop_finance_report(day-6,day,a,null,null,0,'overview')->'totals';
 if not totals @> '{"count":2,"receipts":46740,"cash_period":59040,"refunds_period":2460,"revenue_net":36000,
  "actual_costs":20001,"product_margin":23000,"contribution":20000,"after_ads":16999,"operating":15999,"incomplete":0}'::jsonb then
  raise exception 'Wrong summary or double-counted advertising / stock purchases: %',totals;
 end if;
 orders:=public.drop_finance_report(day-6,day,a,null,null,0,'orders')->'rows';
 if (select sum((row->>'allocated_ads')::numeric) from jsonb_array_elements(orders) row)<>2501 then
  raise exception 'Allocation does not add up to the exact campaign spend';
 end if;
 select (row->>'allocated_ads')::numeric into alloc from jsonb_array_elements(orders) row where row->>'id'=o1::text;
 if (public.drop_finance_report(day-6,day,a,'PRODUCT-XL','delivered',0,'orders')#>>'{rows,0,allocated_ads}')::numeric
    is distinct from alloc then raise exception 'Applying SKU or status filter redistributed campaign spend'; end if;
 report:=public.drop_finance_report(day-6,day,a,'PRODUCT-XL',null,0,'products');
 if not report#>'{rows,0}' @> '{"sku":"PRODUCT-XL","sold":3,"margin":23000,"result":17499}'::jsonb then
  raise exception 'Wrong variant profitability';
 end if;
 report:=public.drop_finance_report(day-6,day,a,null,null,0,'marketing');
 if not report#>'{rows,0}' @> '{"spend":2501,"conversions":2,"revenue":36000,"break_even_roas":1.8,"break_even_cpa":10000}'::jsonb
  or abs((report#>>'{rows,0,roas}')::numeric-36000.0/2501)>0.0001 then raise exception 'Wrong ROAS or break-even'; end if;
 totals:=public.drop_finance_report(day-6,day,b,null,null,0,'overview')->'totals';
 if not totals @> '{"count":1,"receipts":0,"revenue_net":30000,"incomplete":1,"operating":null}'::jsonb then
  raise exception 'Recognized on delivery or incomplete-data isolation incorrect';
 end if;
 if not exists(select from jsonb_array_elements(public.drop_finance_report(day-6,day,null,null,null,0,'stores')->'rows') row
  where row->>'id'=b and row->'operating'='null'::jsonb) then raise exception 'Store comparison missing'; end if;
 if public.drop_order_operations(o1)->'finance'<>'[]'::jsonb then
  raise exception 'Old panel would misclassify new ledger categories';
 end if;
 perform public.drop_update_fulfillment(old_order,'cancelled');
 if not public.drop_finance_order(old_order)->'order' @> '{"revenue_gross":0,"receipts":12300,"refunds":0}'::jsonb then
  raise exception 'Cancellation changed the cash ledger or recognized revenue';
 end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if public.drop_finance_order(current_setting('drop.fin_o1')::uuid) is not null
  or public.drop_finance_config(current_setting('drop.fin_a')) is not null
  or exists(select from drop_private.finance_order_facts)
  or exists(select from drop_private.finance_product_prices) then
  raise exception 'Non-admin can read financial data';
 end if;
 begin
  perform public.drop_finance_report(current_date,current_date,null,null,null,0,'overview');
  raise exception 'Non-admin can run finance report';
 exception when insufficient_privilege then null;
 end;
 begin
  perform public.drop_finance_write('settings',current_setting('drop.fin_a'),'{}');
  raise exception 'Non-admin can write finance data';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;
do $$
begin
 if has_function_privilege('anon','public.drop_finance_order(uuid)','EXECUTE')
  or has_function_privilege('anon','public.drop_finance_import(text,jsonb)','EXECUTE')
  or has_table_privilege('authenticated','drop_private.order_financial_entries','UPDATE') then
  raise exception 'Finance role grants too broad';
 end if;
end $$;
select 'Snapshot, VAT, recognition, allocations, history, atomic CSV and RLS passed' as result;
rollback;
