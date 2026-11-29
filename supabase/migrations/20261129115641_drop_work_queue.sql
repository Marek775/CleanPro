create function public.drop_work_queue(
 p_store_id text, p_new_page integer, p_shipping_page integer, p_cases_page integer
)
returns jsonb
language sql stable security invoker set search_path = ''
as $$
 with groups(kind,page,priority) as (
  values ('new',p_new_page,1),('shipping',p_shipping_page,2),('cases',p_cases_page,3)
 ), work as (
  select 'new' as kind,o.id,o.store_id,o.created_at,0::bigint as open_cases,array[]::text[] as missing
  from public.orders o
  where o.fulfillment_status='new' and (p_store_id is null or o.store_id=p_store_id)
  union all
  select 'shipping',o.id,o.store_id,o.created_at,0,
   array_remove(array[
    case when o.shipping_source is null then 'source' end,
    case when o.shipping_carrier is null then 'carrier' end,
    case when o.tracking_number is null then 'tracking' end,
    case when o.shipping_source='supplier' and o.supplier_reference is null then 'supplier' end
   ],null)
  from public.orders o
  where o.fulfillment_status='processing' and (p_store_id is null or o.store_id=p_store_id)
   and (o.shipping_source is null or o.shipping_carrier is null or o.tracking_number is null
    or (o.shipping_source='supplier' and o.supplier_reference is null))
  union all
  select 'cases',o.id,o.store_id,min(c.created_at),count(*),array[]::text[]
  from public.orders o join drop_private.order_cases c on c.order_id=o.id
  where c.status<>'closed' and (p_store_id is null or o.store_id=p_store_id)
  group by o.id,o.store_id
 ), ranked as (
  select work.*,row_number() over (partition by kind order by created_at,id) as position,
   count(*) over (partition by kind) as total
  from work
 ), batches as (
  select g.kind,g.priority,coalesce(max(r.total),0) as total,
   coalesce(jsonb_agg(jsonb_build_object('order_id',r.id,'store_id',r.store_id,'since',r.created_at,
    'open_cases',r.open_cases,'missing',r.missing) order by r.position)
    filter (where r.position between 1+15*greatest(g.page,0)::bigint and 15+15*greatest(g.page,0)::bigint),
    '[]'::jsonb) as orders
  from groups g left join ranked r using(kind)
  group by g.kind,g.priority
 )
 select coalesce(jsonb_agg(jsonb_build_object('kind',kind,'total',total,'orders',orders) order by priority),'[]')
 from batches where (select public.drop_is_admin())
$$;

revoke all on function public.drop_work_queue(text,integer,integer,integer) from public,anon;
grant execute on function public.drop_work_queue(text,integer,integer,integer) to authenticated;
