-- Old Preview builds only understand the original ledger categories.
create or replace function public.drop_order_operations(p_order_id uuid)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select jsonb_build_object(
  'notes',coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at desc)
   from drop_private.order_notes n where n.order_id=o.id),'[]'),
  'cases',coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('history',
   coalesce((select jsonb_agg(to_jsonb(h) order by h.id) from drop_private.case_history h where h.case_id=c.id),'[]'))
   order by c.created_at desc) from drop_private.order_cases c where c.order_id=o.id),'[]'),
  'finance',coalesce((select jsonb_agg(to_jsonb(f) order by f.created_at desc)
   from drop_private.order_financial_entries f where f.order_id=o.id and f.source='legacy' and f.voided_at is null),'[]')
 ) from public.orders o where o.id=p_order_id
$$;

create or replace function public.drop_profitability(p_store_id text)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 with amounts as (
  select o.id,o.payment_status,o.fulfillment_status,o.total_grosz,
   coalesce(sum(f.amount_grosz) filter (where f.kind='refund'),0) as refunds,
   coalesce(sum(f.amount_grosz) filter (where f.kind<>'refund'),0) as costs,
   coalesce(bool_or(f.kind='product'),false) as has_product_cost
  from public.orders o
  left join drop_private.order_financial_entries f on f.order_id=o.id and f.source='legacy' and f.voided_at is null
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
