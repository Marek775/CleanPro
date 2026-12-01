-- Dedicated Preview database. Keep the existing order ledger as the source of booked amounts.
alter table drop_private.order_financial_entries
 alter column order_id drop not null,
 add column store_id text references public.stores(id),
 add column incurred_on date,
 add column vat_grosz bigint,
 add column certainty text not null default 'actual',
 add column campaign text,
 add column source text not null default 'legacy',
 add column external_ref text,
 add column voided_at timestamptz,
 add column voided_by uuid,
 add column void_reason text;

update drop_private.order_financial_entries f set store_id=o.store_id,
 incurred_on=(f.created_at at time zone 'Europe/Warsaw')::date
from public.orders o where o.id=f.order_id;

alter table drop_private.order_financial_entries
 alter column store_id set not null,
 alter column incurred_on set not null,
 drop constraint order_financial_entries_kind_check,
 drop constraint order_financial_entries_amount_grosz_check,
 add check (kind in ('product','delivery','packaging','payment_fee','advertising','refund','complaint','subscription','other','receipt')),
 add check (amount_grosz between 0 and 1000000000),
 add check (certainty in ('estimated','actual')),
 add check (vat_grosz between 0 and amount_grosz),
 add check (order_id is not null or kind not in ('receipt','refund')),
 add check (kind not in ('receipt','refund') or (certainty='actual' and amount_grosz>0 and vat_grosz is null)),
 add check (kind<>'subscription' or order_id is null),
 add check (campaign is null or (kind='advertising' and length(campaign) between 1 and 100)),
 add check (source in ('legacy','manual','csv')),
 add check (length(external_ref) between 1 and 120),
 add check ((voided_at is null and voided_by is null and void_reason is null) or
  (voided_at is not null and voided_by is not null and length(void_reason) between 1 and 300));
create unique index finance_entries_reference on drop_private.order_financial_entries(store_id,external_ref)
 where external_ref is not null;
create index finance_entries_store_date on drop_private.order_financial_entries(store_id,incurred_on desc,id);
create index finance_entries_store_overhead on drop_private.order_financial_entries(store_id,incurred_on)
 where order_id is null and voided_at is null;

create table drop_private.finance_settings (
 store_id text primary key references public.stores(id),
 currency text not null default 'PLN' check (currency='PLN'),
 recognition text not null default 'receipt' check (recognition in ('receipt','shipped','delivered')),
 sales_vat_bp integer check (sales_vat_bp between 0 and 10000),
 marketing_allocation text not null default 'none' check (marketing_allocation in ('none','revenue')),
 revision integer not null default 1,
 changed_at timestamptz not null default clock_timestamp(),
 actor_id uuid not null
);
create table drop_private.finance_product_prices (
 id uuid primary key,
 store_id text not null references public.stores(id),
 sku text not null check (length(sku) between 1 and 80),
 gross_grosz bigint not null check (gross_grosz between 0 and 1000000000),
 vat_grosz bigint not null check (vat_grosz between 0 and gross_grosz),
 certainty text not null check (certainty in ('estimated','actual')),
 changed_at timestamptz not null default clock_timestamp(),
 actor_id uuid not null
);
create index finance_product_prices_latest on drop_private.finance_product_prices(store_id,sku,changed_at desc,id);
create table drop_private.finance_item_costs (
 item_id uuid primary key references public.order_items(id),
 price_id uuid references drop_private.finance_product_prices(id),
 unit_gross_grosz bigint not null check (unit_gross_grosz between 0 and 1000000000),
 unit_vat_grosz bigint not null check (unit_vat_grosz between 0 and unit_gross_grosz),
 certainty text not null check (certainty in ('estimated','actual')),
 changed_at timestamptz not null default clock_timestamp(),
 actor_id uuid
);
create table drop_private.finance_order_review (
 order_id uuid primary key references public.orders(id),
 recognition text not null check (recognition in ('receipt','shipped','delivered')),
 sales_vat_bp integer check (sales_vat_bp between 0 and 10000),
 sales_vat_exact bigint check (sales_vat_exact>=0),
 campaign text check (length(campaign) between 1 and 100),
 reviewed_at timestamptz,
 reviewed_status text,
 revision integer not null default 0,
 changed_at timestamptz not null default clock_timestamp(),
 actor_id uuid
);
create table drop_private.finance_audit (
 id bigint generated always as identity primary key,
 store_id text not null references public.stores(id),
 order_id uuid references public.orders(id),
 action text not null,
 actor_id uuid not null,
 changed_at timestamptz not null default clock_timestamp(),
 previous jsonb,
 current_data jsonb
);
create index finance_audit_store on drop_private.finance_audit(store_id,id desc);
create index finance_audit_order on drop_private.finance_audit(order_id,id desc);

do $$
declare tab text;
begin
 foreach tab in array array['finance_settings','finance_product_prices','finance_item_costs','finance_order_review','finance_audit'] loop
  execute format('alter table drop_private.%I enable row level security',tab);
  execute format('revoke all on drop_private.%I from public,anon,authenticated',tab);
  execute format('grant select on drop_private.%I to authenticated',tab);
  execute format('create policy admin_read on drop_private.%I for select to authenticated using ((select drop_private.drop_is_admin()))',tab);
 end loop;
end $$;

create function drop_private.finance_validate_entry()
returns trigger language plpgsql set search_path=''
as $$
declare
 o public.orders%rowtype;
 receipts bigint;
 refunds bigint;
begin
 if new.order_id is not null then
  select * into strict o from public.orders where id=new.order_id for update;
  if new.store_id is distinct from o.store_id and new.store_id is not null then
   raise sqlstate 'PT422' using message='Order belongs to another store';
  end if;
  new.store_id:=o.store_id;
  if new.source<>'legacy' then
   if new.kind in ('receipt','refund') then
    select coalesce(sum(amount_grosz) filter(where kind='receipt'),0),
     coalesce(sum(amount_grosz) filter(where kind='refund'),0) into receipts,refunds
    from drop_private.order_financial_entries where order_id=new.order_id and voided_at is null;
    if (new.kind='receipt' and receipts+new.amount_grosz>o.total_grosz)
     or (new.kind='refund' and refunds+new.amount_grosz>receipts) then
     raise sqlstate 'PT422' using message='Cash ledger exceeds order or recorded receipts';
    end if;
   elsif new.kind='product' and (exists (
    select from public.order_items i join drop_private.finance_item_costs c on c.item_id=i.id where i.order_id=o.id
   ) or exists(select from drop_private.order_financial_entries f where f.order_id=o.id and f.kind='product' and f.voided_at is null)) then
    raise sqlstate 'PT422' using message='Product cost already recorded; use item costs or void the aggregate';
   end if;
  end if;
 end if;
 new.incurred_on:=coalesce(new.incurred_on,(new.created_at at time zone 'Europe/Warsaw')::date);
 return new;
end $$;
create trigger drop_finance_ledger_prepare before insert on drop_private.order_financial_entries
 for each row execute function drop_private.finance_validate_entry();

create function drop_private.finance_snapshot_order()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
 insert into drop_private.finance_order_review(order_id,recognition,sales_vat_bp)
 select new.id,coalesce(s.recognition,'receipt'),s.sales_vat_bp
 from (select 1) x left join drop_private.finance_settings s on s.store_id=new.store_id;
 return new;
end $$;
create trigger drop_finance_order_setup after insert on public.orders
 for each row execute function drop_private.finance_snapshot_order();

create function drop_private.finance_snapshot_item()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
 insert into drop_private.finance_item_costs(item_id,price_id,unit_gross_grosz,unit_vat_grosz,certainty,actor_id)
 select new.id,p.id,p.gross_grosz,p.vat_grosz,p.certainty,p.actor_id
 from public.orders o join drop_private.finance_product_prices p on p.store_id=o.store_id and p.sku=new.sku
 where o.id=new.order_id order by p.changed_at desc,p.id limit 1;
 return new;
end $$;
create trigger drop_finance_item_setup after insert on public.order_items
 for each row execute function drop_private.finance_snapshot_item();

create function drop_private.finance_write(p_action text,p_store text,p_data jsonb)
returns void language plpgsql security definer set search_path=''
as $$
declare
 actor uuid:=auth.uid();
 entry_id uuid:=(p_data->>'id')::uuid;
 order_id_arg uuid:=(p_data->>'order_id')::uuid;
 item uuid:=(p_data->>'item_id')::uuid;
 gross bigint:=(p_data->>'gross_grosz')::bigint;
 vat bigint:=(p_data->>'vat_grosz')::bigint;
 quality text:=p_data->>'certainty';
 title text:=nullif(btrim(p_data->>'description'),'');
 campaign_arg text:=nullif(btrim(p_data->>'campaign'),'');
 source_arg text:=p_data->>'source';
 kind_arg text:=p_data->>'kind';
 external_arg text:=nullif(btrim(p_data->>'external_ref'),'');
 day date:=(p_data->>'incurred_on')::date;
 expected integer:=(p_data->>'revision')::integer;
 curr_order public.orders%rowtype;
 entry drop_private.order_financial_entries%rowtype;
 settings drop_private.finance_settings%rowtype;
 submitted_price drop_private.finance_product_prices%rowtype;
 review drop_private.finance_order_review%rowtype;
 item_cost drop_private.finance_item_costs%rowtype;
 old_value jsonb;
 new_value jsonb;
 item_change timestamptz;
begin
 if actor is null or not drop_private.drop_is_admin() then
  raise sqlstate '42501' using message='Access denied';
 end if;
 perform 1 from public.stores where id=p_store for no key update;
 if not found then raise sqlstate 'PT404' using message='Store not found'; end if;

 if p_action='void' then
  select * into entry from drop_private.order_financial_entries f where f.id=entry_id and f.store_id=p_store;
  if not found then raise sqlstate 'PT404' using message='Entry not found'; end if;
  order_id_arg:=entry.order_id;
 elsif p_action='item' then
  select i.order_id into order_id_arg from public.order_items i where i.id=item;
  if not found then raise sqlstate 'PT404' using message='Item not found'; end if;
 end if;
 if order_id_arg is not null then
  select * into curr_order from public.orders o where o.id=order_id_arg and o.store_id=p_store for update;
  if not found then raise sqlstate 'PT404' using message='Order not found in store'; end if;
 end if;

 case p_action
 when 'entry' then
  if entry_id is null or source_arg is null or source_arg not in ('manual','csv')
   or day is null or day> (now() at time zone 'Europe/Warsaw')::date
   or (kind_arg not in ('receipt','refund') and vat is null)
   or (source_arg='csv' and external_arg is null) then
   raise sqlstate 'PT422' using message='Invalid ledger fields';
  end if;
  select * into entry from drop_private.order_financial_entries f
  where f.id=entry_id or (external_arg is not null and f.store_id=p_store and f.external_ref=external_arg)
  order by (f.id=entry_id) desc limit 1;
  if found then
   if (entry.store_id,entry.order_id,entry.amount_grosz,entry.vat_grosz,entry.certainty,entry.kind,entry.description,
    entry.campaign,entry.source,entry.external_ref,entry.incurred_on) is distinct from
    (p_store,order_id_arg,gross,vat,quality,kind_arg,title,campaign_arg,source_arg,external_arg,day) then
    raise sqlstate 'PT409' using message='Conflicting ledger reference';
   end if;
   return;
  end if;
  insert into drop_private.order_financial_entries(id,store_id,order_id,kind,amount_grosz,vat_grosz,certainty,
   description,campaign,source,external_ref,incurred_on,actor_id)
  values(entry_id,p_store,order_id_arg,kind_arg,gross,vat,quality,title,campaign_arg,source_arg,external_arg,day,actor);
  -- Ledger rows already retain actor and timestamp, including reversals.
  return;

 when 'void' then
  if entry.voided_at is not null then return; end if;
  if entry.kind='receipt' and (
   (select coalesce(sum(amount_grosz),0) from drop_private.order_financial_entries
    where order_id=entry.order_id and kind='receipt' and voided_at is null and id<>entry.id) <
   (select coalesce(sum(amount_grosz),0) from drop_private.order_financial_entries
    where order_id=entry.order_id and kind='refund' and voided_at is null)
  ) then raise sqlstate 'PT409' using message='Review linked refunds first'; end if;
  if title is null then raise sqlstate 'PT422' using message='Correction reason is required'; end if;
  update drop_private.order_financial_entries set voided_at=clock_timestamp(),voided_by=actor,void_reason=title where id=entry.id;
  return;

 when 'settings' then
  if order_id_arg is not null then raise sqlstate 'PT422' using message='Unexpected order'; end if;
  select * into settings from drop_private.finance_settings where store_id=p_store;
  if coalesce(settings.revision,0) is distinct from expected then
   raise sqlstate 'PT409' using message='Settings changed';
  end if;
  old_value:=to_jsonb(settings);
  insert into drop_private.finance_settings as f(store_id,currency,recognition,sales_vat_bp,marketing_allocation,actor_id)
  values(p_store,p_data->>'currency',p_data->>'recognition',(p_data->>'sales_vat_bp')::integer,p_data->>'marketing_allocation',actor)
  on conflict (store_id) do update set currency=excluded.currency,recognition=excluded.recognition,
   sales_vat_bp=excluded.sales_vat_bp,marketing_allocation=excluded.marketing_allocation,
   revision=f.revision+1,changed_at=clock_timestamp(),actor_id=actor
  returning to_jsonb(f) into new_value;

 when 'price' then
  if order_id_arg is not null then raise sqlstate 'PT422' using message='Unexpected order'; end if;
  select * into submitted_price from drop_private.finance_product_prices where id=entry_id;
  if found then
   if (submitted_price.store_id,submitted_price.sku,submitted_price.gross_grosz,submitted_price.vat_grosz,submitted_price.certainty)
    is distinct from (p_store,nullif(btrim(p_data->>'sku'),''),gross,vat,quality) then
    raise sqlstate 'PT409' using message='Price reference already used';
   end if;
   return;
  end if;
  insert into drop_private.finance_product_prices(id,store_id,sku,gross_grosz,vat_grosz,certainty,actor_id)
   values(entry_id,p_store,nullif(btrim(p_data->>'sku'),''),gross,vat,quality,actor);
  return;

 when 'review' then
  if curr_order.id is null or vat>curr_order.total_grosz then raise sqlstate 'PT422' using message='Invalid order VAT'; end if;
  select * into review from drop_private.finance_order_review where order_id=curr_order.id;
  if coalesce(review.revision,0) is distinct from expected then
   raise sqlstate 'PT409' using message='Review changed';
  end if;
  old_value:=to_jsonb(review);
  insert into drop_private.finance_order_review as r(order_id,recognition,sales_vat_bp,sales_vat_exact,
   campaign,reviewed_at,reviewed_status,revision,actor_id)
  values(curr_order.id,p_data->>'recognition',(p_data->>'sales_vat_bp')::integer,vat,campaign_arg,
   case when (p_data->>'reviewed')::boolean then clock_timestamp() end,
   case when (p_data->>'reviewed')::boolean then curr_order.fulfillment_status end,expected+1,actor)
  on conflict (order_id) do update set recognition=excluded.recognition,sales_vat_bp=excluded.sales_vat_bp,
   sales_vat_exact=excluded.sales_vat_exact,campaign=excluded.campaign,reviewed_at=excluded.reviewed_at,
   reviewed_status=excluded.reviewed_status,revision=excluded.revision,actor_id=excluded.actor_id,changed_at=clock_timestamp()
  returning to_jsonb(r) into new_value;

 when 'item' then
  if exists(select from drop_private.order_financial_entries f
   where f.order_id=curr_order.id and f.kind='product' and f.voided_at is null) then
   raise sqlstate 'PT422' using message='Void aggregate product cost before entering item costs';
  end if;
  item_change:=(p_data->>'changed_at')::timestamptz;
  select * into item_cost from drop_private.finance_item_costs where item_id=item;
  if item_cost.changed_at is distinct from item_change then raise sqlstate 'PT409' using message='Item cost changed'; end if;
  if title is null or length(title)>300 then raise sqlstate 'PT422' using message='Correction reason is required'; end if;
  old_value:=to_jsonb(item_cost);
  insert into drop_private.finance_item_costs as c(item_id,unit_gross_grosz,unit_vat_grosz,certainty,actor_id)
  values(item,gross,vat,quality,actor)
  on conflict (item_id) do update set price_id=null,unit_gross_grosz=excluded.unit_gross_grosz,
   unit_vat_grosz=excluded.unit_vat_grosz,certainty=excluded.certainty,changed_at=clock_timestamp(),actor_id=actor
  returning to_jsonb(c) || jsonb_build_object('reason',title) into new_value;

 else raise sqlstate 'PT422' using message='Invalid finance operation';
 end case;
 insert into drop_private.finance_audit(store_id,order_id,action,actor_id,previous,current_data)
 values(p_store,order_id_arg,p_action,actor,old_value,new_value);
exception when check_violation or not_null_violation or foreign_key_violation or invalid_text_representation
 or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
 raise sqlstate 'PT422' using message='Invalid finance data';
end $$;

create function public.drop_finance_write(p_action text,p_store text,p_data jsonb)
returns void language sql set search_path=''
as $$ select drop_private.finance_write(p_action,p_store,p_data) $$;

create function public.drop_finance_import(p_store text,p_rows jsonb)
returns integer language plpgsql set search_path=''
as $$
declare payload jsonb;
begin
 if auth.uid() is null or not public.drop_is_admin() then raise sqlstate '42501' using message='Access denied'; end if;
 if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 200 then
  raise sqlstate 'PT422' using message='Import accepts 1–200 entries';
 end if;
 for payload in select value from jsonb_array_elements(p_rows) loop
  if nullif(btrim(payload->>'external_ref'),'') is null then
   raise sqlstate 'PT422' using message='Import requires a stable reference';
  end if;
  perform drop_private.finance_write('entry',p_store,payload || '{"source":"csv"}');
 end loop;
 return jsonb_array_length(p_rows);
end $$;

revoke all on function drop_private.finance_validate_entry(), drop_private.finance_snapshot_order(),
 drop_private.finance_snapshot_item(), drop_private.finance_write(text,text,jsonb), public.drop_finance_write(text,text,jsonb),
 public.drop_finance_import(text,jsonb) from public,anon,authenticated;
grant execute on function drop_private.finance_write(text,text,jsonb), public.drop_finance_write(text,text,jsonb),
 public.drop_finance_import(text,jsonb) to authenticated;
create view drop_private.finance_order_facts with (security_invoker=true) as
with raw as (
 select o.id,o.order_number,o.store_id,o.created_at,(o.created_at at time zone 'Europe/Warsaw')::date as order_day,
  o.fulfillment_status,o.payment_status,o.total_grosz as ordered,o.shipping_grosz,o.fee_grosz,o.discount_grosz,
  r.campaign,coalesce(r.recognition,'receipt') as recognition,
  coalesce(r.sales_vat_exact,round(o.total_grosz::numeric*r.sales_vat_bp/(10000+r.sales_vat_bp))) as order_vat,
  r.reviewed_at,r.reviewed_status,
  coalesce(l.receipts,0) as receipts,coalesce(l.refunds,0) as refunds,
  i.items,i.missing as missing_items,i.purchase_known,i.purchase_actual,i.purchase_estimated,i.purchase_vat,
  l.aggregate_cost,l.aggregate_actual,l.aggregate_estimated,l.aggregate_vat,l.aggregate_tax_missing,
  coalesce(l.variable_actual,0) as variable_actual,coalesce(l.variable_estimated,0) as variable_estimated,
  coalesce(l.variable_gross,0) as variable_gross,coalesce(l.variable_vat,0) as variable_vat,
  coalesce(l.variable_tax_missing,false) as variable_tax_missing,
  coalesce(l.variable_estimates,false) as variable_estimates,
  greatest(i.changed,l.changed) as latest_cost_change,
  i.has_estimate as item_estimates
 from public.orders o left join drop_private.finance_order_review r on r.order_id=o.id
 cross join lateral (
  select count(*) as items,count(*) filter(where c.item_id is null) as missing,
   sum(i.quantity*c.unit_gross_grosz) as purchase_known,
   sum(i.quantity*(c.unit_gross_grosz-c.unit_vat_grosz)) filter(where c.certainty='actual') as purchase_actual,
   sum(i.quantity*(c.unit_gross_grosz-c.unit_vat_grosz)) filter(where c.certainty='estimated') as purchase_estimated,
   sum(i.quantity*c.unit_vat_grosz) as purchase_vat,
   coalesce(bool_or(c.certainty='estimated'),false) as has_estimate,max(c.changed_at) as changed
  from public.order_items i left join drop_private.finance_item_costs c on c.item_id=i.id where i.order_id=o.id
 ) i
 cross join lateral (
  select sum(amount_grosz) filter(where kind='receipt' and voided_at is null) as receipts,
   sum(amount_grosz) filter(where kind='refund' and voided_at is null) as refunds,
   sum(amount_grosz) filter(where kind='product' and voided_at is null) as aggregate_cost,
   sum(amount_grosz-vat_grosz) filter(where kind='product' and certainty='actual' and voided_at is null) as aggregate_actual,
   sum(amount_grosz-vat_grosz) filter(where kind='product' and certainty='estimated' and voided_at is null) as aggregate_estimated,
   sum(vat_grosz) filter(where kind='product' and voided_at is null) as aggregate_vat,
   bool_or(vat_grosz is null) filter(where kind='product' and voided_at is null) as aggregate_tax_missing,
   sum(amount_grosz-vat_grosz) filter(where kind not in ('receipt','refund','product') and certainty='actual' and voided_at is null) as variable_actual,
   sum(amount_grosz-vat_grosz) filter(where kind not in ('receipt','refund','product') and certainty='estimated' and voided_at is null) as variable_estimated,
   sum(amount_grosz) filter(where kind not in ('receipt','refund','product') and voided_at is null) as variable_gross,
   sum(vat_grosz) filter(where kind not in ('receipt','refund','product') and voided_at is null) as variable_vat,
   bool_or(vat_grosz is null) filter(where kind not in ('receipt','refund','product') and voided_at is null) as variable_tax_missing,
   bool_or(certainty='estimated') filter(where kind not in ('receipt','refund','product') and voided_at is null) as variable_estimates,
   max(greatest(created_at,voided_at)) as changed
  from drop_private.order_financial_entries where order_id=o.id
 ) l
), amounts as (
 select raw.*,
  case when fulfillment_status='cancelled' then 0
   when refunds>receipts or (payment_status='refunded' and refunds<>ordered) then null
   when (recognition='receipt' and receipts>=ordered)
    or (recognition='shipped' and fulfillment_status in ('shipped','delivered'))
    or (recognition='delivered' and fulfillment_status='delivered') then ordered-refunds
   else 0 end as revenue_gross,
  coalesce(aggregate_cost,purchase_known,0) as product_gross,
  coalesce(case when aggregate_cost is not null then aggregate_actual else purchase_actual end,0) as product_actual,
  coalesce(case when aggregate_cost is not null then aggregate_estimated else purchase_estimated end,0) as product_estimated,
  coalesce(case when aggregate_cost is not null then aggregate_vat else purchase_vat end,0) as product_vat,
  case when aggregate_cost is not null then coalesce(aggregate_tax_missing,false) else false end as product_tax_missing,
  case when aggregate_cost is not null then coalesce(aggregate_estimated is not null,false) else item_estimates end as has_product_estimates,
  (aggregate_cost is null and (items=0 or missing_items>0)) as product_missing
 from raw
), assessed as (
 select amounts.*,
  case when revenue_gross=0 then 0
   when order_vat is not null then round(order_vat*revenue_gross / nullif(ordered,0)::numeric) end as revenue_vat,
  array_remove(array[
   case when product_missing then 'product_missing' end,
   case when aggregate_cost is not null and purchase_known is not null then 'duplicate_product' end,
   case when product_tax_missing or variable_tax_missing then 'cost_vat' end,
   case when order_vat is null and ordered>0 and (revenue_gross is null or revenue_gross<>0) then 'sales_vat' end,
   case when variable_estimates or has_product_estimates then 'estimated' end,
   case when (payment_status in ('paid','refunded') and receipts<ordered) or refunds>receipts then 'receipt_missing' end,
   case when payment_status='refunded' and refunds<>ordered then 'refund_missing' end,
   case when reviewed_at is null or reviewed_status is distinct from fulfillment_status
    or latest_cost_change>reviewed_at then 'review_missing' end
  ],null) as gaps
 from amounts
)
select id,order_number,store_id,created_at,order_day,fulfillment_status,payment_status,campaign,recognition,
 ordered,order_vat,shipping_grosz,fee_grosz,discount_grosz,receipts,refunds,
 revenue_gross,revenue_vat,revenue_gross-revenue_vat as revenue_net,
 product_gross+variable_gross as known_cost_gross,product_vat+variable_vat as known_cost_vat,
 product_actual+variable_actual as known_actual_net,product_estimated+variable_estimated as known_estimated_net,
 product_actual,product_estimated,variable_actual,aggregate_cost is not null as aggregate_product,gaps,
 case when cardinality(gaps)=0 then revenue_gross-revenue_vat-product_actual end as product_margin,
 case when cardinality(gaps)=0 then revenue_gross-revenue_vat-product_actual-variable_actual end as contribution
from assessed;

revoke all on drop_private.finance_order_facts from public,anon,authenticated;
grant select on drop_private.finance_order_facts to authenticated;
create index orders_finance_dates on public.orders(created_at,store_id,id);
create index order_items_finance_sku on public.order_items(sku,order_id);

create function public.drop_finance_order(p_order uuid)
returns jsonb language sql stable set search_path=''
as $$
 select jsonb_build_object('order',to_jsonb(f),'review',coalesce(
  (select to_jsonb(r) from drop_private.finance_order_review r where r.order_id=f.id),
  '{"revision":0,"recognition":"receipt"}'::jsonb),
  'items',coalesce((
   select jsonb_agg(to_jsonb(i) || jsonb_build_object('cost',to_jsonb(c)) order by i.sku,i.id)
   from public.order_items i left join drop_private.finance_item_costs c on c.item_id=i.id where i.order_id=f.id
  ),'[]'::jsonb),
  'entries',coalesce((select jsonb_agg(to_jsonb(e) order by e.incurred_on desc,e.created_at desc,e.id)
   from drop_private.order_financial_entries e where e.order_id=f.id and e.store_id=f.store_id),'[]'::jsonb),
  'audit',coalesce((select jsonb_agg(to_jsonb(a) order by a.id desc) from (
   select * from drop_private.finance_audit x where x.order_id=f.id and x.store_id=f.store_id order by x.id desc limit 50
  ) a),'[]'::jsonb))
 from drop_private.finance_order_facts f where f.id=p_order and (select public.drop_is_admin())
$$;

create function public.drop_finance_config(p_store text)
returns jsonb language sql stable set search_path=''
as $$
 select jsonb_build_object('settings',coalesce((select to_jsonb(s) from drop_private.finance_settings s where s.store_id=p_store),
  '{"revision":0,"currency":"PLN","recognition":"receipt","marketing_allocation":"none"}'::jsonb),
  'prices',coalesce((select jsonb_agg(to_jsonb(p) order by p.changed_at desc,p.id) from (
   select * from drop_private.finance_product_prices where store_id=p_store order by changed_at desc,id limit 100
  ) p),'[]'::jsonb),
  'audit',coalesce((select jsonb_agg(to_jsonb(a) order by a.id desc) from (
   select * from drop_private.finance_audit where store_id=p_store and order_id is null order by id desc limit 50
  ) a),'[]'::jsonb))
 from public.stores where id=p_store and (select public.drop_is_admin())
$$;

create function public.drop_finance_report(p_from date,p_to date,p_store text,p_sku text,p_status text,p_page integer,p_kind text)
returns jsonb language plpgsql stable set search_path=''
as $$
declare report jsonb;
begin
 if auth.uid() is null or not public.drop_is_admin() then raise sqlstate '42501' using message='Access denied'; end if;
 if p_from is null or p_to is null or p_to<p_from or p_to-p_from>365
  or p_from<date '2000-01-01' or p_to>date '2100-01-01' or coalesce(p_page,0) not between 0 and 10000
  or length(p_sku)>80 or (p_status is not null and p_status not in ('new','processing','shipped','delivered','cancelled'))
  or p_kind is null or p_kind not in ('overview','orders','products','stores','marketing','entries') then
  raise sqlstate 'PT422' using message='Invalid report scope';
 end if;
 -- All financial comparisons use PLN and only this dedicated environment's data.
 with base as materialized (
  select f.* from drop_private.finance_order_facts f
  where f.created_at >= (p_from::timestamp at time zone 'Europe/Warsaw')
   and f.created_at < ((p_to+1)::timestamp at time zone 'Europe/Warsaw')
   and (p_store is null or f.store_id=p_store)
 ), scoped as materialized (
  select b.* from base b where (p_status is null or b.fulfillment_status=p_status)
  and (p_sku is null or exists(select from public.order_items i where i.order_id=b.id and i.sku=p_sku))
 ), ledger as materialized (
  select e.* from drop_private.order_financial_entries e where e.incurred_on between p_from and p_to
  and (p_store is null or e.store_id=p_store)
  and ((p_sku is null and p_status is null)
   or (e.order_id is not null and exists(select from scoped where id=e.order_id)))
 ), overhead as materialized (
  select * from ledger where order_id is null and voided_at is null and kind<>'product'
 ), budgets as (
  select store_id,campaign,sum(amount_grosz-vat_grosz) filter(where certainty='actual') as net,
   bool_or(certainty='estimated' or vat_grosz is null) as pending
  from overhead where kind='advertising' and campaign is not null group by store_id,campaign
 ), attribution_base as (
  select store_id,campaign,sum(revenue_net) filter(where revenue_net>0) as net
  from base where campaign is not null group by store_id,campaign
 ), allocated as (
  select f.id,case when f.revenue_net>0 and s.marketing_allocation='revenue' and not b.pending and a.net>0
   then f.revenue_net*b.net/a.net end as allocated_ads
  from scoped f join budgets b using(store_id,campaign) join attribution_base a using(store_id,campaign)
  join drop_private.finance_settings s using(store_id)
 ), stores as (
  select s.id,s.name,
   count(f.id) as count, count(f.id) filter(where cardinality(f.gaps)>0) as incomplete,
   count(f.id) filter(where f.contribution<0) as losses,
   coalesce(sum(f.ordered),0) as ordered,coalesce(sum(f.receipts),0) as receipts,coalesce(sum(f.refunds),0) as refunds,
   coalesce(sum(f.revenue_gross),0) as revenue_gross,sum(f.revenue_vat) as revenue_vat,
   sum(f.revenue_net) as revenue_net,
   coalesce(sum(f.known_actual_net),0) as direct_actual,coalesce(sum(f.known_estimated_net),0) as direct_estimated,
   case when count(f.id) filter(where f.contribution is null)=0 then sum(f.contribution) end as contribution,
   case when count(f.id) filter(where f.product_margin is null)=0 then sum(f.product_margin) end as product_margin
  from public.stores s left join scoped f on f.store_id=s.id
  where p_store is null or s.id=p_store group by s.id,s.name
 ), shared as (
  select store_id,coalesce(sum(amount_grosz-vat_grosz) filter(where certainty='actual'),0) as actual,
   coalesce(sum(amount_grosz-vat_grosz) filter(where certainty='estimated'),0) as estimate,
   coalesce(sum(amount_grosz-vat_grosz) filter(where kind='advertising' and certainty='actual'),0) as ads,
   bool_or(vat_grosz is null or certainty='estimated') as pending
  from overhead group by store_id
 ), store_report as (
  select s.*,coalesce(h.actual,0) as shared_actual,coalesce(h.estimate,0) as shared_estimated,
   s.direct_actual+coalesce(h.actual,0) as actual_costs,s.direct_estimated+coalesce(h.estimate,0) as estimated_costs,
   case when p_sku is null and p_status is null and (s.count>0 or h.actual is not null)
    and s.incomplete=0 and not coalesce(h.pending,false) then coalesce(s.contribution,0)-coalesce(h.ads,0) end as after_ads,
   case when p_sku is null and p_status is null and (s.count>0 or h.actual is not null)
    and s.incomplete=0 and not coalesce(h.pending,false) then coalesce(s.contribution,0)-coalesce(h.actual,0) end as operating,
   coalesce(h.pending,false) as overhead_pending
  from stores s left join shared h on h.store_id=s.id
 ), totals as (
  select coalesce(sum(count),0) as count,coalesce(sum(incomplete),0) as incomplete,coalesce(sum(losses),0) as losses,
   coalesce(sum(ordered),0) as ordered,coalesce(sum(receipts),0) as receipts,coalesce(sum(refunds),0) as refunds,
   coalesce(sum(revenue_gross),0) as revenue_gross,sum(revenue_vat) as revenue_vat,sum(revenue_net) as revenue_net,
   coalesce(sum(actual_costs),0) as actual_costs,coalesce(sum(estimated_costs),0) as estimated_costs,
   case when sum(incomplete)=0 then sum(contribution) end as contribution,
   case when sum(incomplete)=0 then sum(product_margin) end as product_margin,
   case when sum(incomplete)=0 and not bool_or(overhead_pending) then sum(after_ads) end as after_ads,
   case when sum(incomplete)=0 and not bool_or(overhead_pending) then sum(operating) end as operating
  from store_report
 ), costs as (
  select category as kind,sum(actual) as actual,sum(estimate) as estimate,sum(unknown) as unknown
  from (
   select e.kind as category,coalesce(sum(e.amount_grosz-e.vat_grosz) filter(where e.certainty='actual'),0) as actual,
    coalesce(sum(e.amount_grosz-e.vat_grosz) filter(where e.certainty='estimated'),0) as estimate,
    count(*) filter(where e.vat_grosz is null) as unknown
   from (
    select e.* from drop_private.order_financial_entries e where e.voided_at is null
     and e.kind not in ('receipt','refund','product') and exists(select from scoped where id=e.order_id)
    union all select * from overhead
   ) e group by e.kind
   union all select 'product',coalesce(sum(f.product_actual),0),
    coalesce(sum(f.product_estimated),0),count(*) filter(where 'product_missing'=any(f.gaps) or 'cost_vat'=any(f.gaps))
    from scoped f
  ) rows group by category
 ), periods as (
  select date_trunc('week',order_day)::date as week,sum(revenue_gross) as gross,sum(revenue_net) as net,
   case when bool_and(contribution is not null) then sum(contribution) end as contribution
  from scoped group by 1
 ), product_items as (
  select i.sku,i.name,i.quantity,f.store_id,f.id,f.revenue_net,f.contribution,f.aggregate_product,
   c.unit_gross_grosz,c.unit_vat_grosz,c.certainty,
   (i.unit_grosz::numeric*i.quantity) / nullif(sum(i.unit_grosz::numeric*i.quantity) over(partition by i.order_id),0) as share,
   f.variable_actual,coalesce(a.allocated_ads,0) as allocated_ads
  from scoped f join public.order_items i on i.order_id=f.id
  left join drop_private.finance_item_costs c on c.item_id=i.id left join allocated a on a.id=f.id
 ), products as (
  select store_id,sku,max(name) as name,sum(quantity) filter(where revenue_net>0) as sold,
   sum(revenue_net*share) as revenue_net,count(distinct id) as orders,
   count(*) filter(where contribution is null or aggregate_product or certainty is distinct from 'actual' or share is null) as incomplete,
   case when bool_and(contribution is not null and not aggregate_product and certainty='actual' and share is not null)
     and count(*) filter(where certainty is null)=0
    then sum(revenue_net*share-quantity*(unit_gross_grosz-unit_vat_grosz)) end as margin,
   case when bool_and(contribution is not null and not aggregate_product and certainty='actual' and share is not null)
     and count(*) filter(where certainty is null)=0
    then sum((revenue_net-variable_actual-allocated_ads)*share-quantity*(unit_gross_grosz-unit_vat_grosz)) end as result
  from product_items where p_sku is null or sku=p_sku group by store_id,sku
 ), spend as (
  select e.store_id,e.campaign,
   sum(e.amount_grosz-e.vat_grosz) filter(where e.certainty='actual') as spend,
   sum(e.amount_grosz-e.vat_grosz) filter(where e.certainty='estimated') as estimate,
   bool_or(e.certainty='estimated' or e.vat_grosz is null) as pending
  from ledger e where e.voided_at is null and e.kind='advertising' group by e.store_id,e.campaign
 ), conversions as (
  select f.store_id,f.campaign,count(*) filter(where f.revenue_net>0) as conversions,sum(f.revenue_net) as revenue,
   case when bool_and(f.contribution is not null) then sum(f.contribution+coalesce(d.direct_ads,0)) end as pre_ads
  from scoped f left join lateral (
   select sum(e.amount_grosz-e.vat_grosz) as direct_ads from drop_private.order_financial_entries e
   where e.order_id=f.id and e.voided_at is null and e.kind='advertising' and e.certainty='actual'
  ) d on true where f.campaign is not null group by f.store_id,f.campaign
 ), campaigns as (
  select coalesce(s.store_id,c.store_id) as store_id,coalesce(s.campaign,c.campaign) as campaign,
   s.spend,s.estimate,c.conversions,c.revenue,
   case when not s.pending and p_sku is null and p_status is null then s.spend/nullif(c.conversions,0) end as cpa,
   case when not s.pending and p_sku is null and p_status is null then c.revenue/nullif(s.spend,0) end as roas,
   case when c.pre_ads>0 and c.revenue>0 and p_sku is null and p_status is null
    then c.revenue/c.pre_ads end as break_even_roas,
   case when c.pre_ads>=0 and p_sku is null and p_status is null then c.pre_ads/nullif(c.conversions,0) end as break_even_cpa
  from spend s full join conversions c on c.store_id=s.store_id and c.campaign=s.campaign
 )
 select case p_kind
 when 'overview' then jsonb_build_object('totals',(select to_jsonb(t) from totals t),
  'costs',coalesce((select jsonb_agg(to_jsonb(c) order by c.actual desc,c.kind) from costs c),'[]'),
  'trend',coalesce((select jsonb_agg(to_jsonb(p) order by p.week) from periods p),'[]'))
 when 'orders' then jsonb_build_object('total',(select count(*) from scoped),
  'rows',coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at desc,r.id) from (
   select f.*,round(a.allocated_ads) as allocated_ads,
    round(f.contribution-coalesce(a.allocated_ads,0)) as result
   from scoped f left join allocated a on a.id=f.id
   order by f.created_at desc,f.id limit 100 offset 100*coalesce(p_page,0)
  ) r),'[]'))
 when 'products' then jsonb_build_object('total',(select count(*) from products),
  'rows',coalesce((select jsonb_agg(to_jsonb(r) order by r.result desc nulls last,r.store_id,r.sku) from (
   select * from products order by result desc nulls last,store_id,sku limit 100 offset 100*coalesce(p_page,0)
  ) r),'[]'))
 when 'stores' then jsonb_build_object('total',(select count(*) from store_report),
  'rows',coalesce((select jsonb_agg(to_jsonb(s) order by s.name,s.id) from (
   select * from store_report order by name,id limit 100 offset 100*coalesce(p_page,0)
  ) s),'[]'))
 when 'marketing' then jsonb_build_object('total',(select count(*) from campaigns),
  'rows',coalesce((select jsonb_agg(to_jsonb(r) order by r.spend desc nulls last,r.store_id,r.campaign) from (
   select * from campaigns order by spend desc nulls last,store_id,campaign limit 100 offset 100*coalesce(p_page,0)
  ) r),'[]'))
 when 'entries' then jsonb_build_object('total',(select count(*) from ledger),
  'rows',coalesce((select jsonb_agg(to_jsonb(r) order by r.incurred_on desc,r.id) from (
   select e.*,o.order_number,e.amount_grosz-e.vat_grosz as net_grosz
   from ledger e left join public.orders o on o.id=e.order_id
   order by e.incurred_on desc,e.id limit 100 offset 100*coalesce(p_page,0)
  ) r),'[]'))
 end into report;
 return report;
end $$;

revoke all on function public.drop_finance_order(uuid),public.drop_finance_config(text),
 public.drop_finance_report(date,date,text,text,text,integer,text) from public,anon,authenticated;
grant execute on function public.drop_finance_order(uuid),public.drop_finance_config(text),
 public.drop_finance_report(date,date,text,text,text,integer,text) to authenticated;
