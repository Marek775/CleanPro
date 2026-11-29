create or replace function drop_private.drop_save_shipping(p_order_id uuid, p_revision integer, p_source text,
 p_carrier text, p_tracking text, p_supplier_reference text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
 order_row public.orders%rowtype;
 carrier text := nullif(btrim(p_carrier), '');
 tracking text := nullif(btrim(p_tracking), '');
 supplier_ref text := nullif(btrim(p_supplier_reference), '');
begin
 if not drop_private.drop_is_admin() then
  raise sqlstate '42501' using message = 'Access denied';
 end if;
 if p_source is null or p_source not in ('self','supplier') or length(carrier) > 60 or carrier ~ '[[:cntrl:]]'
  or (tracking is not null and tracking !~ '^[A-Za-z0-9][-A-Za-z0-9 ./]{2,79}$')
  or (supplier_ref is not null and supplier_ref !~ '^[A-Za-z0-9][-A-Za-z0-9 ./]{0,79}$')
  or (p_source = 'self' and supplier_ref is not null) then
  raise sqlstate 'PT422' using message = 'Invalid shipping information';
 end if;
 select * into order_row from public.orders where id = p_order_id for update;
 if not found then raise sqlstate 'PT404' using message = 'Order not found'; end if;
 if order_row.fulfillment_status not in ('new','processing') then
  raise sqlstate 'PT409' using message = 'Shipping details are locked';
 end if;
 if (order_row.shipping_source,order_row.shipping_carrier,order_row.tracking_number,order_row.supplier_reference)
   is not distinct from (p_source,carrier,tracking,supplier_ref) then return; end if;
 if order_row.shipping_revision is distinct from p_revision then
  raise sqlstate 'PT409' using message = 'Shipping information has changed';
 end if;

 update public.orders set shipping_source = p_source, shipping_carrier = carrier,
  tracking_number = tracking, supplier_reference = supplier_ref,
  shipping_revision = shipping_revision + 1 where id = p_order_id;
 insert into drop_private.shipping_history(order_id,actor_id,previous_source,shipping_source,
  shipping_carrier,tracking_number,supplier_reference)
 values (p_order_id,auth.uid(),order_row.shipping_source,p_source,carrier,tracking,supplier_ref);
end
$$;
revoke all on function drop_private.drop_save_shipping(uuid,integer,text,text,text,text) from public,anon;
grant execute on function drop_private.drop_save_shipping(uuid,integer,text,text,text,text) to authenticated;

create or replace function drop_private.require_cleanpro_shipping_details()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if old.fulfillment_status <> 'shipped' and new.fulfillment_status = 'shipped'
  and (new.shipping_source is null or new.shipping_carrier is null or new.tracking_number is null
       or (new.shipping_source = 'supplier' and new.supplier_reference is null)) then
  raise sqlstate 'PT409' using message = 'Complete shipping details before dispatch';
 end if;
 return new;
end
$$;

create index orders_created_id_idx on public.orders(created_at desc,id desc);

create table drop_private.operation_requests (
 id uuid primary key,
 actor_id uuid not null,
 action text not null,
 payload jsonb not null
);
alter table drop_private.operation_requests enable row level security;
revoke all on drop_private.operation_requests from public,anon,authenticated;

create table drop_private.order_notes (
 id uuid primary key,
 order_id uuid not null references public.orders(id),
 actor_id uuid not null,
 body text not null check (length(body) between 1 and 1000),
 created_at timestamptz not null default clock_timestamp()
);
create index order_notes_order_idx on drop_private.order_notes(order_id,created_at desc);

create table drop_private.order_cases (
 id uuid primary key,
 order_id uuid not null references public.orders(id),
 kind text not null check (kind in ('return','complaint')),
 status text not null default 'open' check (status in ('open','review','accepted','rejected','closed')),
 reason text not null check (length(reason) between 1 and 1000),
 resolution text check (length(resolution) between 1 and 1000),
 created_at timestamptz not null default clock_timestamp(),
 actor_id uuid not null
);
create index order_cases_order_idx on drop_private.order_cases(order_id,created_at desc);
create table drop_private.case_history (
 id bigint generated always as identity primary key,
 case_id uuid not null references drop_private.order_cases(id),
 old_status text not null,
 new_status text not null,
 resolution text,
 actor_id uuid not null,
 created_at timestamptz not null default clock_timestamp()
);
create index case_history_case_idx on drop_private.case_history(case_id,id);

create table drop_private.suppliers (
 id uuid primary key,
 store_id text not null references public.stores(id),
 name text not null check (length(name) between 1 and 120),
 contact text check (length(contact) <= 200),
 unique (store_id,name),
 unique (store_id,id)
);
create table drop_private.inventory (
 store_id text not null references public.stores(id),
 sku text not null check (length(sku) between 1 and 80),
 name text not null check (length(name) between 1 and 120),
 supplier_id uuid,
 available integer not null default 0 check (available between 0 and 1000000),
 threshold integer not null default 0 check (threshold between 0 and 1000000),
 primary key (store_id,sku),
 foreign key (store_id,supplier_id) references drop_private.suppliers(store_id,id)
);
create index inventory_supplier_idx on drop_private.inventory(store_id,supplier_id);
create table drop_private.stock_movements (
 id uuid primary key,
 store_id text not null,
 sku text not null,
 delta integer not null check (delta <> 0),
 reason text not null check (length(reason) between 1 and 300),
 balance integer not null,
 actor_id uuid not null,
 created_at timestamptz not null default clock_timestamp(),
 foreign key (store_id,sku) references drop_private.inventory(store_id,sku)
);
create index stock_movements_item_idx on drop_private.stock_movements(store_id,sku,created_at desc);

create table drop_private.order_financial_entries (
 id uuid primary key,
 order_id uuid not null references public.orders(id),
 kind text not null check (kind in ('product','delivery','payment_fee','advertising','other','refund')),
 amount_grosz bigint not null check (amount_grosz between 1 and 1000000000),
 description text not null check (length(description) between 1 and 300),
 actor_id uuid not null,
 created_at timestamptz not null default clock_timestamp()
);
create index order_financial_entries_order_idx on drop_private.order_financial_entries(order_id,created_at desc);

create table drop_private.notifications (
 id bigint generated always as identity primary key,
 store_id text not null references public.stores(id),
 order_id uuid references public.orders(id),
 kind text not null,
 detail text not null,
 created_at timestamptz not null default clock_timestamp()
);
create index notifications_order_idx on drop_private.notifications(order_id);
create index notifications_store_idx on drop_private.notifications(store_id,id desc);
create table drop_private.notification_reads (
 notification_id bigint not null references drop_private.notifications(id),
 actor_id uuid not null,
 primary key(notification_id,actor_id)
);

do $$
declare table_name text;
begin
 foreach table_name in array array['order_notes','order_cases','case_history','suppliers','inventory',
  'stock_movements','order_financial_entries','notifications','notification_reads'] loop
  execute format('alter table drop_private.%I enable row level security',table_name);
  execute format('revoke all on drop_private.%I from public, anon, authenticated',table_name);
  execute format('grant select on drop_private.%I to authenticated',table_name);
  execute format('create policy admin_read on drop_private.%I for select to authenticated using ((select drop_private.drop_is_admin())%s)',
   table_name,case when table_name='notification_reads' then ' and actor_id = (select auth.uid())' else '' end);
 end loop;
end $$;

create function drop_private.record_order_notification()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
 if tg_op = 'INSERT' then
  insert into drop_private.notifications(store_id,order_id,kind,detail)
   values (new.store_id,new.id,'order','new');
 elsif old.fulfillment_status is distinct from new.fulfillment_status then
  insert into drop_private.notifications(store_id,order_id,kind,detail)
   values (new.store_id,new.id,'order',new.fulfillment_status);
 end if;
 return new;
end $$;
revoke all on function drop_private.record_order_notification() from public,anon,authenticated;
create trigger drop_order_notification after insert or update of fulfillment_status on public.orders
 for each row execute function drop_private.record_order_notification();

create function public.drop_order_operations(p_order_id uuid)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select jsonb_build_object(
  'notes',coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at desc)
   from drop_private.order_notes n where n.order_id=o.id),'[]'),
  'cases',coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('history',
   coalesce((select jsonb_agg(to_jsonb(h) order by h.id) from drop_private.case_history h where h.case_id=c.id),'[]'))
   order by c.created_at desc) from drop_private.order_cases c where c.order_id=o.id),'[]'),
  'finance',coalesce((select jsonb_agg(to_jsonb(f) order by f.created_at desc)
   from drop_private.order_financial_entries f where f.order_id=o.id),'[]')
 ) from public.orders o where o.id=p_order_id
$$;

create function public.drop_store_operations(p_store_id text)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select jsonb_build_object(
  'suppliers',coalesce((select jsonb_agg(to_jsonb(s) order by s.name)
   from drop_private.suppliers s where s.store_id=p_store_id),'[]'),
  'inventory',coalesce((select jsonb_agg(to_jsonb(i) order by i.sku)
   from drop_private.inventory i where i.store_id=p_store_id),'[]'),
  'movements',coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at desc) from
   (select * from drop_private.stock_movements where store_id=p_store_id
    order by created_at desc,id desc limit 50) m),'[]'),
  'notifications',coalesce((select jsonb_agg(to_jsonb(n) || jsonb_build_object('read',
    exists(select from drop_private.notification_reads r where r.notification_id=n.id))
    order by n.id desc) from
   (select * from drop_private.notifications where store_id=p_store_id order by id desc limit 50) n),'[]')
 ) from public.stores s where s.id=p_store_id
$$;

create function public.drop_profitability(p_store_id text)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 with amounts as (
  select o.id,o.payment_status,o.fulfillment_status,o.total_grosz,
   coalesce(sum(f.amount_grosz) filter (where f.kind='refund'),0) as refunds,
   coalesce(sum(f.amount_grosz) filter (where f.kind<>'refund'),0) as costs,
   coalesce(bool_or(f.kind='product'),false) as has_product_cost
  from public.orders o
  left join drop_private.order_financial_entries f on f.order_id=o.id
  where o.store_id=p_store_id group by o.id
 ), totals as (
  select count(*) as orders,
   count(*) filter (where payment_status='paid' and not has_product_cost) as paid_without_product_cost,
   coalesce(sum(total_grosz) filter (where payment_status='pending' and fulfillment_status<>'cancelled'),0) as pending_grosz,
   coalesce(sum(total_grosz) filter (where payment_status in ('paid','refunded')),0) as sales_grosz,
   coalesce(sum(case when payment_status='refunded' then total_grosz else refunds end),0) as refunds_grosz,
   coalesce(sum(costs),0) as costs_grosz
  from amounts
 )
 select to_jsonb(t) || jsonb_build_object('margin_grosz',sales_grosz-refunds_grosz-costs_grosz)
 from totals t where exists(select from public.stores where id=p_store_id)
$$;

-- Only the invoker wrapper is exposed through PostgREST. The private function
-- verifies admin membership before acquiring locks or accessing operational data.
create function drop_private.save_operation(p_action text,p_data jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare
 actor uuid := auth.uid();
 operation_id uuid;
 order_id_arg uuid;
 store_id_arg text := p_data->>'store_id';
 sku_arg text := btrim(p_data->>'sku');
 body_arg text := nullif(btrim(p_data->>'body'),'');
 name_arg text := nullif(btrim(p_data->>'name'),'');
 kind_arg text := p_data->>'kind';
 status_arg text := p_data->>'status';
 order_row public.orders%rowtype;
 case_row drop_private.order_cases%rowtype;
 stock_row drop_private.inventory%rowtype;
 amount bigint;
 new_balance bigint;
 saved_request drop_private.operation_requests%rowtype;
begin
 if not drop_private.drop_is_admin() then
  raise sqlstate '42501' using message='Access denied';
 end if;
 operation_id := (p_data->>'id')::uuid;
 order_id_arg := (p_data->>'order_id')::uuid;
 if p_action in ('note','case_open','supplier','inventory','stock','finance') then
  insert into drop_private.operation_requests(id,actor_id,action,payload)
   values(operation_id,actor,p_action,p_data) on conflict do nothing;
  if not found then
   select * into strict saved_request from drop_private.operation_requests where id=operation_id;
   if (saved_request.actor_id,saved_request.action,saved_request.payload)
    is distinct from (actor,p_action,p_data) then
    raise sqlstate 'PT409' using message='Conflicting operation retry';
   end if;
   return;
  end if;
 end if;
 if p_action in ('note','case_open','finance') then
  select * into order_row from public.orders where id=order_id_arg for update;
  if not found then raise sqlstate 'PT404' using message='Order not found'; end if;
 end if;
 case p_action
 when 'note' then
  insert into drop_private.order_notes(id,order_id,actor_id,body)
   values(operation_id,order_id_arg,actor,body_arg);
 when 'case_open' then
  if order_row.fulfillment_status not in ('shipped','delivered') then
   raise sqlstate 'PT409' using message='Order must be shipped';
  end if;
  insert into drop_private.order_cases(id,order_id,actor_id,kind,reason)
   values(operation_id,order_id_arg,actor,kind_arg,body_arg);
  insert into drop_private.notifications(store_id,order_id,kind,detail)
   values(order_row.store_id,order_id_arg,kind_arg,'open');
 when 'case_status' then
  select * into case_row from drop_private.order_cases where id=operation_id for update;
  if not found then raise sqlstate 'PT404' using message='Case not found'; end if;
  if case_row.status=status_arg and (body_arg is null or case_row.resolution=body_arg) then return; end if;
  if not coalesce((case_row.status='open' and status_arg='review') or
   (case_row.status='review' and status_arg in ('accepted','rejected') and body_arg is not null) or
   (case_row.status in ('accepted','rejected') and status_arg='closed'),false) then
   raise sqlstate 'PT409' using message='Invalid case transition';
  end if;
  update drop_private.order_cases set status=status_arg,
   resolution=case when status_arg in ('accepted','rejected') then body_arg else resolution end
   where id=operation_id;
  insert into drop_private.case_history(case_id,old_status,new_status,resolution,actor_id)
   values(operation_id,case_row.status,status_arg,case when status_arg in ('accepted','rejected') then body_arg end,actor);
  insert into drop_private.notifications(store_id,order_id,kind,detail)
   select store_id,id,case_row.kind,status_arg from public.orders where id=case_row.order_id;
 when 'supplier' then
  insert into drop_private.suppliers(id,store_id,name,contact)
   values(operation_id,store_id_arg,name_arg,nullif(btrim(p_data->>'contact'),''));
 when 'inventory' then
  insert into drop_private.inventory(store_id,sku,name,supplier_id,threshold)
   values(store_id_arg,sku_arg,name_arg,(p_data->>'supplier_id')::uuid,(p_data->>'threshold')::integer)
   on conflict(store_id,sku) do update set name=excluded.name,supplier_id=excluded.supplier_id,
    threshold=excluded.threshold;
 when 'stock' then
  amount := (p_data->>'delta')::integer;
  select * into stock_row from drop_private.inventory where store_id=store_id_arg and sku=sku_arg for update;
  if not found then raise sqlstate 'PT404' using message='SKU not found'; end if;
  new_balance := stock_row.available+amount;
  if new_balance not between 0 and 1000000 then
   raise sqlstate 'PT409' using message='Invalid stock balance';
  end if;
  insert into drop_private.stock_movements(id,store_id,sku,delta,reason,balance,actor_id)
   values(operation_id,store_id_arg,sku_arg,amount,body_arg,new_balance,actor);
  update drop_private.inventory set available=new_balance where store_id=store_id_arg and sku=sku_arg;
  if stock_row.available>stock_row.threshold and new_balance<=stock_row.threshold then
   insert into drop_private.notifications(store_id,kind,detail) values(store_id_arg,'stock',sku_arg);
  end if;
 when 'finance' then
  amount := (p_data->>'amount_grosz')::bigint;
  if kind_arg='refund' and (order_row.payment_status <> 'paid' or
   amount+(select coalesce(sum(amount_grosz),0) from drop_private.order_financial_entries
    where order_id=order_id_arg and kind='refund')>order_row.total_grosz) then
   raise sqlstate 'PT409' using message='Refund exceeds recognized sale';
  end if;
  insert into drop_private.order_financial_entries(id,order_id,kind,amount_grosz,description,actor_id)
   values(operation_id,order_id_arg,kind_arg,amount,body_arg,actor);
 when 'notification_read' then
  insert into drop_private.notification_reads(notification_id,actor_id)
   values((p_data->>'notification_id')::bigint,actor) on conflict do nothing;
 else
  raise sqlstate 'PT422' using message='Invalid operation';
 end case;
exception
 when check_violation or not_null_violation or foreign_key_violation or
  invalid_text_representation or numeric_value_out_of_range or string_data_right_truncation then
  raise sqlstate 'PT422' using message='Invalid operation data';
end $$;

create function public.drop_save_operation(p_action text,p_data jsonb)
returns void language sql security invoker set search_path = ''
as $$ select drop_private.save_operation(p_action,p_data) $$;

revoke all on function drop_private.save_operation(text,jsonb),public.drop_save_operation(text,jsonb),
 public.drop_order_operations(uuid),public.drop_store_operations(text),public.drop_profitability(text) from public,anon;
grant execute on function drop_private.save_operation(text,jsonb),public.drop_save_operation(text,jsonb),
 public.drop_order_operations(uuid),public.drop_store_operations(text),public.drop_profitability(text) to authenticated;
