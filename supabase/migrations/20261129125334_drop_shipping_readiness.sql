-- Shared dispatch checks for the order detail, work queue and write guard.
create function drop_private.shipping_blockers(o public.orders, recipient jsonb)
returns text[] language sql immutable set search_path = ''
as $$
 select array_remove(array[
  case o.payment_status when 'pending' then 'payment_pending' when 'failed' then 'payment_failed'
   when 'refunded' then 'payment_refunded' end,
  case when recipient is null or nullif(btrim(recipient->>'name'),'') is null
   or nullif(btrim(recipient->>'email'),'') is null or nullif(btrim(recipient->>'phone'),'') is null
   or not coalesce((o.checkout_delivery='locker' and nullif(btrim(recipient->>'lockerCode'),'') is not null)
    or (o.checkout_delivery='courier' and nullif(btrim(recipient->>'street'),'') is not null
     and nullif(btrim(recipient->>'postalCode'),'') is not null
     and nullif(btrim(recipient->>'city'),'') is not null),false) then 'recipient' end,
  case when nullif(btrim(o.shipping_source),'') is null then 'source' end,
  case when nullif(btrim(o.shipping_carrier),'') is null then 'carrier' end,
  case when nullif(btrim(o.tracking_number),'') is null then 'tracking' end,
  case when o.shipping_source='supplier' and nullif(btrim(o.supplier_reference),'') is null then 'supplier' end
 ],null)
$$;
revoke all on function drop_private.shipping_blockers(public.orders,jsonb) from public,anon;
grant execute on function drop_private.shipping_blockers(public.orders,jsonb) to authenticated;

create or replace function drop_private.require_cleanpro_shipping_details()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if new.fulfillment_status='shipped' and old.fulfillment_status is distinct from new.fulfillment_status then
  if cardinality(drop_private.shipping_blockers(new,
   (select d.recipient from drop_private.delivery_details d where d.order_id=new.id)))>0 then
   raise sqlstate 'PT409' using message='Order is not ready for dispatch';
  end if;
 end if;
 return new;
end $$;

create function public.drop_shipping_readiness(p_order_id uuid)
returns text[] language sql stable security invoker set search_path = ''
as $$
 select drop_private.shipping_blockers(o,d.recipient)
 from public.orders o left join drop_private.delivery_details d on d.order_id=o.id
 where o.id=p_order_id
$$;
revoke all on function public.drop_shipping_readiness(uuid) from public,anon;
grant execute on function public.drop_shipping_readiness(uuid) to authenticated;

-- Keep the original work queue endpoint compatible with existing previews.
create function public.drop_dispatch_work_queue(
 p_store_id text,p_new_page integer,p_shipping_page integer,p_ready_page integer,p_cases_page integer
)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 with retained as (
  select case x->>'kind' when 'new' then 1 else 4 end as priority,
   case x->>'kind' when 'new' then jsonb_set(x,'{orders}',coalesce((
    select jsonb_agg(item || jsonb_build_object('missing',array(
     select code from unnest(drop_private.shipping_blockers(o,d.recipient)) code
     where code in ('payment_pending','payment_failed','payment_refunded','recipient')
    )) order by position)
    from jsonb_array_elements(x->'orders') with ordinality j(item,position)
    join public.orders o on o.id=(item->>'order_id')::uuid
    left join drop_private.delivery_details d on d.order_id=o.id
   ),'[]'::jsonb)) else x end as group_json
  from jsonb_array_elements(public.drop_work_queue(p_store_id,p_new_page,0,p_cases_page)) x
  where x->>'kind' in ('new','cases')
 ), candidates as (
  select o.id,o.store_id,o.created_at,b.missing
  from public.orders o left join drop_private.delivery_details d on d.order_id=o.id
  cross join lateral (select drop_private.shipping_blockers(o,d.recipient) as missing) b
  where o.fulfillment_status='processing' and (p_store_id is null or o.store_id=p_store_id)
 ), ranked as (
  select *,row_number() over (partition by cardinality(missing)=0 order by created_at,id) as position,
   count(*) over (partition by cardinality(missing)=0) as total
  from candidates
 ), dispatch_groups(kind,priority,ready,page) as (
  values ('shipping',2,false,p_shipping_page),('ready',3,true,p_ready_page)
 ), dispatch as (
  select g.priority,jsonb_build_object('kind',g.kind,'total',coalesce(max(r.total),0),
   'orders',coalesce(jsonb_agg(jsonb_build_object('order_id',r.id,'store_id',r.store_id,
    'since',r.created_at,'missing',r.missing) order by r.position)
    filter (where r.position between 1+15*greatest(g.page,0)::bigint and 15+15*greatest(g.page,0)::bigint),
    '[]'::jsonb)) as group_json
  from dispatch_groups g left join ranked r on (cardinality(r.missing)=0)=g.ready
  group by g.priority,g.kind
 )
 select coalesce(jsonb_agg(group_json order by priority),'[]'::jsonb)
 from (select * from retained union all select * from dispatch) groups
 where (select public.drop_is_admin())
$$;
revoke all on function public.drop_dispatch_work_queue(text,integer,integer,integer,integer) from public,anon;
grant execute on function public.drop_dispatch_work_queue(text,integer,integer,integer,integer) to authenticated;
