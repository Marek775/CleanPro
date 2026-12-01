alter table public.orders
 add column shipping_supplier_id uuid,
 add column supplier_handoff_at timestamptz,
 add column logistics_managed boolean not null default false,
 add constraint orders_shipping_supplier_fk foreign key (store_id,shipping_supplier_id)
  references drop_private.suppliers(store_id,id),
 add constraint orders_shipping_supplier_route check (
  (shipping_supplier_id is null or shipping_source is not distinct from 'supplier')
  and (supplier_handoff_at is null or shipping_supplier_id is not null)
 );
create index orders_shipping_supplier_idx on public.orders(store_id,shipping_supplier_id)
 where shipping_supplier_id is not null;

alter table drop_private.store_fulfillment_settings
 add column default_supplier_id uuid,
 add column dispatch_target_hours integer not null default 48 check (dispatch_target_hours between 1 and 720),
 add constraint store_default_supplier_fk foreign key (store_id,default_supplier_id)
  references drop_private.suppliers(store_id,id),
 add constraint store_default_supplier_route check (
  default_supplier_id is null or shipping_source is not distinct from 'supplier'
 );
create index store_default_supplier_idx on drop_private.store_fulfillment_settings(store_id,default_supplier_id)
 where default_supplier_id is not null;

create table drop_private.supplier_dispatch_history (
 id bigint generated always as identity primary key,
 order_id uuid not null references public.orders(id),
 actor_id uuid,
 changed_at timestamptz not null default clock_timestamp(),
 previous_supplier_id uuid references drop_private.suppliers(id),
 supplier_id uuid references drop_private.suppliers(id),
 previous_handoff_at timestamptz,
 handoff_at timestamptz
);
create index supplier_dispatch_history_order_idx on drop_private.supplier_dispatch_history(order_id,id);
create index supplier_dispatch_history_previous_supplier_idx on drop_private.supplier_dispatch_history(previous_supplier_id);
create index supplier_dispatch_history_supplier_idx on drop_private.supplier_dispatch_history(supplier_id);
alter table drop_private.supplier_dispatch_history enable row level security;
revoke all on drop_private.supplier_dispatch_history from public,anon,authenticated;
grant select on drop_private.supplier_dispatch_history to authenticated;
create policy admin_read_supplier_dispatch_history on drop_private.supplier_dispatch_history
 for select to authenticated using ((select drop_private.drop_is_admin()));

create function drop_private.normalize_shipping_assignment()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if new.shipping_source is distinct from 'supplier' then
  new.shipping_supplier_id := null;
  new.supplier_handoff_at := null;
 elsif new.supplier_reference is distinct from old.supplier_reference then
  new.supplier_handoff_at := null;
 end if;
 return new;
end $$;
create trigger drop_normalize_shipping_assignment before update of shipping_source on public.orders
 for each row execute function drop_private.normalize_shipping_assignment();

create function drop_private.record_supplier_dispatch()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
 insert into drop_private.supplier_dispatch_history(order_id,actor_id,previous_supplier_id,supplier_id,
  previous_handoff_at,handoff_at)
 values(new.id,auth.uid(),old.shipping_supplier_id,new.shipping_supplier_id,old.supplier_handoff_at,new.supplier_handoff_at);
 return new;
end $$;
create trigger drop_record_supplier_dispatch after update on public.orders
 for each row when ((old.shipping_supplier_id,old.supplier_handoff_at)
  is distinct from (new.shipping_supplier_id,new.supplier_handoff_at))
 execute function drop_private.record_supplier_dispatch();

create function drop_private.normalize_store_supplier()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if new.shipping_source is distinct from 'supplier' then new.default_supplier_id := null; end if;
 return new;
end $$;
create trigger drop_normalize_store_supplier before update of shipping_source on drop_private.store_fulfillment_settings
 for each row execute function drop_private.normalize_store_supplier();

create function drop_private.apply_order_logistics_defaults()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
 -- Fill the route on a fresh checkout. Preserve explicitly entered shipping information.
 update public.orders o set shipping_source=f.shipping_source,shipping_carrier=coalesce(o.shipping_carrier,f.carrier),
  shipping_supplier_id=f.default_supplier_id,logistics_managed=true,
  shipping_revision=o.shipping_revision+1
 from drop_private.store_fulfillment_settings f
 where o.id=new.order_id and o.store_id=f.store_id and o.fulfillment_status='new'
  and o.shipping_revision=0 and o.shipping_source is null and f.shipping_source is not null;
 return new;
end $$;
create trigger drop_apply_order_logistics_defaults after insert on drop_private.delivery_details
 for each row execute function drop_private.apply_order_logistics_defaults();

create function drop_private.save_order_logistics(
 p_order_id uuid,p_revision integer,p_source text,p_carrier text,p_tracking text,
 p_supplier_reference text,p_supplier_id uuid,p_handed_off boolean
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
 o public.orders%rowtype;
 handoff timestamptz;
 revision_advanced boolean;
begin
 if not drop_private.drop_is_admin() then raise sqlstate '42501' using message='Access denied'; end if;
 select * into o from public.orders where id=p_order_id for update;
 if not found then raise sqlstate 'PT404' using message='Order not found'; end if;
 if o.fulfillment_status not in ('new','processing') or o.shipping_revision is distinct from p_revision then
  raise sqlstate 'PT409' using message='Shipping information has changed or is locked';
 end if;
 if (p_source='supplier' and (p_supplier_id is null or not exists (
   select from drop_private.suppliers s where s.store_id=o.store_id and s.id=p_supplier_id
  ))) or (p_source='self' and (p_supplier_id is not null or p_handed_off))
  or (p_handed_off and nullif(btrim(p_supplier_reference),'') is null) then
  raise sqlstate 'PT422' using message='Select a supplier from the order store and record the handoff reference';
 end if;
 if p_source='supplier' and p_handed_off then
  handoff := case when o.shipping_supplier_id=p_supplier_id
   and o.supplier_reference=nullif(btrim(p_supplier_reference),'') and o.supplier_handoff_at is not null
   then o.supplier_handoff_at else clock_timestamp() end;
 end if;
 perform drop_private.drop_save_shipping(p_order_id,p_revision,p_source,p_carrier,p_tracking,p_supplier_reference);

 select shipping_revision<>p_revision into revision_advanced from public.orders where id=p_order_id;
 update public.orders set shipping_supplier_id=p_supplier_id,supplier_handoff_at=handoff,logistics_managed=true,
  shipping_revision=shipping_revision+case when revision_advanced then 0 else 1 end
 where id=p_order_id and (shipping_supplier_id,supplier_handoff_at,logistics_managed)
  is distinct from (p_supplier_id,handoff,true);
end $$;

create function public.drop_save_order_logistics(
 p_order_id uuid,p_revision integer,p_source text,p_carrier text,p_tracking text,
 p_supplier_reference text,p_supplier_id uuid,p_handed_off boolean
)
returns void language sql set search_path = ''
as $$
 select drop_private.save_order_logistics(p_order_id,p_revision,p_source,p_carrier,p_tracking,
  p_supplier_reference,p_supplier_id,p_handed_off)
$$;

create function drop_private.save_store_logistics(
 p_store_id text,p_revision integer,p_source text,p_carrier text,p_sender_address text,p_return_address text,
 p_support_email text,p_default_supplier_id uuid,p_dispatch_target_hours integer
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
 current_revision integer;
begin
 if not drop_private.drop_is_admin() then raise sqlstate '42501' using message='Access denied'; end if;
 perform 1 from public.stores where id=p_store_id for no key update;
 if not found then raise sqlstate 'PT404' using message='Store not found'; end if;
 select coalesce((select revision from drop_private.store_fulfillment_settings where store_id=p_store_id),0)
 into current_revision;
 if current_revision is distinct from p_revision then
  raise sqlstate 'PT409' using message='Store settings have changed';
 end if;
 if p_dispatch_target_hours is null or p_dispatch_target_hours not between 1 and 720
  or (p_default_supplier_id is not null and (nullif(btrim(p_source),'') is distinct from 'supplier' or not exists (
   select from drop_private.suppliers s where s.store_id=p_store_id and s.id=p_default_supplier_id
  ))) then raise sqlstate 'PT422' using message='Invalid logistics settings'; end if;
 perform drop_private.save_store_fulfillment_settings(p_store_id,p_revision,p_source,p_carrier,
  p_sender_address,p_return_address,p_support_email);
 insert into drop_private.store_fulfillment_settings(store_id,revision,updated_at,updated_by,dispatch_target_hours)
 values(p_store_id,1,clock_timestamp(),auth.uid(),p_dispatch_target_hours)
 on conflict (store_id) do update set
  dispatch_target_hours=p_dispatch_target_hours,default_supplier_id=p_default_supplier_id,
  revision=greatest(drop_private.store_fulfillment_settings.revision,p_revision+1),
  updated_at=clock_timestamp(),updated_by=auth.uid()
 where (drop_private.store_fulfillment_settings.dispatch_target_hours,
  drop_private.store_fulfillment_settings.default_supplier_id)
  is distinct from (p_dispatch_target_hours,p_default_supplier_id);
end $$;

create function public.drop_save_store_logistics(
 p_store_id text,p_revision integer,p_source text,p_carrier text,p_sender_address text,p_return_address text,
 p_support_email text,p_default_supplier_id uuid,p_dispatch_target_hours integer
)
returns void language sql set search_path = ''
as $$
 select drop_private.save_store_logistics(p_store_id,p_revision,p_source,p_carrier,p_sender_address,p_return_address,
  p_support_email,p_default_supplier_id,p_dispatch_target_hours)
$$;

create function public.drop_order_logistics(p_order_id uuid)
returns jsonb language sql stable set search_path = ''
as $$
 select jsonb_build_object(
  'suppliers',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name) order by s.name,s.id)
   from drop_private.suppliers s where s.store_id=o.store_id),'[]'::jsonb),
  'history',coalesce((select jsonb_agg(jsonb_build_object(
   'actor_id',h.actor_id,'changed_at',h.changed_at,'previous_supplier',before_supplier.name,
   'supplier',after_supplier.name,'previous_handoff_at',h.previous_handoff_at,'handoff_at',h.handoff_at
  ) order by h.id) from drop_private.supplier_dispatch_history h
  left join drop_private.suppliers before_supplier on before_supplier.id=h.previous_supplier_id
  left join drop_private.suppliers after_supplier on after_supplier.id=h.supplier_id
  where h.order_id=o.id),'[]'::jsonb)
 ) from public.orders o where o.id=p_order_id and (select public.drop_is_admin())
$$;

CREATE OR REPLACE FUNCTION drop_private.shipping_blockers(o public.orders, recipient jsonb)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 select array_remove(array[
  case when o.payment_status='pending' and o.checkout_payment_method is distinct from 'cod' then 'payment_pending' when o.payment_status='failed' then 'payment_failed' when o.payment_status='refunded' then 'payment_refunded' end,
  case when recipient is null or nullif(btrim(recipient->>'name'),'') is null
   or nullif(btrim(recipient->>'email'),'') is null or nullif(btrim(recipient->>'phone'),'') is null
   or not coalesce((o.checkout_delivery='locker' and nullif(btrim(recipient->>'lockerCode'),'') is not null)
    or (o.checkout_delivery='courier' and nullif(btrim(recipient->>'street'),'') is not null
     and nullif(btrim(recipient->>'postalCode'),'') is not null
     and nullif(btrim(recipient->>'city'),'') is not null),false) then 'recipient' end,
  case when nullif(btrim(o.shipping_source),'') is null then 'source' end,
  case when nullif(btrim(o.shipping_carrier),'') is null then 'carrier' end,
  case when nullif(btrim(o.tracking_number),'') is null then 'tracking' end,
  case when o.shipping_source='supplier' and nullif(btrim(o.supplier_reference),'') is null then 'supplier' end,
  case when o.shipping_source='supplier' and o.logistics_managed and o.shipping_supplier_id is null then 'supplier_assignment' end,
  case when o.shipping_source='supplier' and o.logistics_managed and o.shipping_supplier_id is not null
   and o.supplier_handoff_at is null then 'supplier_handoff' end
 ],null)
$function$;

-- Use the current dispatch queues and add a paginated, store-scoped alert group.
-- The target starts at order creation for orders that can be processed while new,
-- and at the latest processing transition for orders already in progress.
create index fulfillment_processing_time_idx on drop_private.fulfillment_history(order_id,changed_at desc)
 where new_status='processing';
create function public.drop_logistics_work_queue(
 p_store_id text,p_new_page integer,p_shipping_page integer,p_ready_page integer,p_cases_page integer,p_overdue_page integer
)
returns jsonb language sql stable set search_path = ''
as $$
 with existing as (
  select data,position
  from jsonb_array_elements(public.drop_dispatch_work_queue_v22(
   p_store_id,p_new_page,p_shipping_page,p_ready_page,p_cases_page)) with ordinality as groups(data,position)
 ), overdue as (
  select o.id,o.store_id,o.order_number,o.shipping_source,
   coalesce(f.changed_at,o.created_at)+make_interval(hours=>coalesce(s.dispatch_target_hours,48)) as deadline
  from public.orders o
  left join drop_private.store_fulfillment_settings s on s.store_id=o.store_id
  left join lateral (
   select h.changed_at from drop_private.fulfillment_history h where h.order_id=o.id and h.new_status='processing'
   order by h.changed_at desc limit 1
  ) f on o.fulfillment_status='processing'
  where (p_store_id is null or o.store_id=p_store_id)
  and (o.fulfillment_status='processing' or (o.fulfillment_status='new' and
   (o.payment_status='paid' or (o.payment_status='pending' and o.checkout_payment_method='cod'
    and o.stripe_test_started_at is null))))
 ), late as (
  select * from overdue where deadline<=now()
 ), groups as (
  select jsonb_set(e.data,'{orders}',coalesce((
   select jsonb_agg(item || jsonb_build_object('shipping_source',o.shipping_source) order by n)
   from jsonb_array_elements(e.data->'orders') with ordinality as entries(item,n)
   join public.orders o on o.id=(item->>'order_id')::uuid
  ),'[]'::jsonb)) as data,e.position
  from existing e
  union all
  select jsonb_build_object('kind','overdue','total',(select count(*) from late),'orders',coalesce((
   select jsonb_agg(jsonb_build_object('order_id',o.id,'store_id',o.store_id,'order_number',o.order_number,
    'since',o.deadline,'shipping_source',o.shipping_source) order by o.deadline,o.id)
   from (select * from late order by deadline,id limit 15 offset 15*greatest(p_overdue_page,0)::bigint) o
  ),'[]'::jsonb)),0
 )
 select case when (select public.drop_is_admin()) then coalesce(jsonb_agg(data order by position),'[]'::jsonb)
  else '[]'::jsonb end from groups
$$;

revoke all on function drop_private.normalize_shipping_assignment(),drop_private.record_supplier_dispatch(),
 drop_private.normalize_store_supplier(),drop_private.apply_order_logistics_defaults() from public,anon,authenticated;
revoke all on function drop_private.save_order_logistics(uuid,integer,text,text,text,text,uuid,boolean),
 public.drop_save_order_logistics(uuid,integer,text,text,text,text,uuid,boolean),
 drop_private.save_store_logistics(text,integer,text,text,text,text,text,uuid,integer),
 public.drop_save_store_logistics(text,integer,text,text,text,text,text,uuid,integer),
 public.drop_order_logistics(uuid),public.drop_logistics_work_queue(text,integer,integer,integer,integer,integer)
 from public,anon,authenticated;
grant execute on function drop_private.save_order_logistics(uuid,integer,text,text,text,text,uuid,boolean),
 public.drop_save_order_logistics(uuid,integer,text,text,text,text,uuid,boolean),
 drop_private.save_store_logistics(text,integer,text,text,text,text,text,uuid,integer),
 public.drop_save_store_logistics(text,integer,text,text,text,text,text,uuid,integer),
 public.drop_order_logistics(uuid),public.drop_logistics_work_queue(text,integer,integer,integer,integer,integer)
 to authenticated;
