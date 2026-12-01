create or replace function public.drop_finance_report(p_from date,p_to date,p_store text,p_sku text,p_status text,p_page integer,p_kind text)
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
  and ((p_sku is null and p_status is null) or exists (
   select from public.orders o where o.id=e.order_id and (p_status is null or o.fulfillment_status=p_status)
   and (p_sku is null or exists(select from public.order_items i where i.order_id=o.id and i.sku=p_sku))
  ))
 ), overhead as materialized (
  select * from ledger where order_id is null and voided_at is null and kind<>'product'
 ), budgets as (
  select store_id,campaign,sum(amount_grosz-vat_grosz) filter(where certainty='actual') as net,
   bool_or(certainty='estimated' or vat_grosz is null) as pending
  from drop_private.order_financial_entries where order_id is null and voided_at is null
   and incurred_on between p_from and p_to and (p_store is null or store_id=p_store)
   and kind='advertising' and campaign is not null group by store_id,campaign
 ), attribution_base as (
  select id,store_id,campaign,revenue_net,
   sum(revenue_net) over(partition by store_id,campaign) as net,
   sum(revenue_net) over(partition by store_id,campaign order by id rows unbounded preceding) as cumulative
  from base where campaign is not null and revenue_net>0
 ), allocated as (
  -- Round cumulative shares so the allocation adds up to the exact number of grosze in a budget.
  select a.id,round(a.cumulative*b.net/a.net)-round((a.cumulative-a.revenue_net)*b.net/a.net) as allocated_ads
  from attribution_base a join budgets b using(store_id,campaign)
  join drop_private.finance_settings s using(store_id)
  where s.marketing_allocation='revenue' and not b.pending
 ), cash as (
  select coalesce(sum(amount_grosz) filter(where kind='receipt'),0) as cash_period,
   coalesce(sum(amount_grosz) filter(where kind='refund'),0) as refunds_period
  from ledger where voided_at is null
 ), stores as (
  select s.id,s.name,
   count(f.id) as count, count(f.id) filter(where cardinality(f.gaps)>0) as incomplete,
   count(f.id) filter(where f.contribution-coalesce(a.allocated_ads,0)<0) as losses,
   coalesce(sum(f.ordered),0) as ordered,coalesce(sum(f.receipts),0) as receipts,coalesce(sum(f.refunds),0) as refunds,
   coalesce(sum(f.revenue_gross),0) as revenue_gross,
   count(f.id) filter(where f.revenue_net is null) as revenue_incomplete,
   case when count(f.id) filter(where f.revenue_net is null)=0 then sum(f.revenue_vat) end as revenue_vat,
   case when count(f.id) filter(where f.revenue_net is null)=0 then sum(f.revenue_net) end as revenue_net,
   coalesce(sum(f.known_actual_net),0) as direct_actual,coalesce(sum(f.known_estimated_net),0) as direct_estimated,
   case when count(f.id) filter(where f.contribution is null)=0 then sum(f.contribution) end as contribution,
   case when count(f.id) filter(where f.product_margin is null)=0 then sum(f.product_margin) end as product_margin
  from public.stores s left join scoped f on f.store_id=s.id left join allocated a on a.id=f.id
  where p_store is null or s.id=p_store group by s.id,s.name
 ), shared as (
  select store_id,coalesce(sum(amount_grosz-vat_grosz) filter(where certainty='actual'),0) as actual,
   coalesce(sum(amount_grosz-vat_grosz) filter(where certainty='estimated'),0) as estimate,
   coalesce(sum(amount_grosz-vat_grosz) filter(where kind in ('delivery','packaging','payment_fee','advertising','complaint')
    and certainty='actual'),0) as variable,
   bool_or(vat_grosz is null or certainty='estimated') as pending
  from overhead group by store_id
 ), store_report as (
  select s.*,coalesce(h.actual,0) as shared_actual,coalesce(h.estimate,0) as shared_estimated,
   s.direct_actual+coalesce(h.actual,0) as actual_costs,s.direct_estimated+coalesce(h.estimate,0) as estimated_costs,
   case when p_sku is null and p_status is null and (s.count>0 or h.actual is not null)
    and s.incomplete=0 and not coalesce(h.pending,false) then coalesce(s.contribution,0)-coalesce(h.variable,0) end as after_ads,
   case when p_sku is null and p_status is null and (s.count>0 or h.actual is not null)
    and s.incomplete=0 and not coalesce(h.pending,false) then coalesce(s.contribution,0)-coalesce(h.actual,0) end as operating,
   coalesce(h.pending,false) as overhead_pending
  from stores s left join shared h on h.store_id=s.id
 ), totals as (
  select coalesce(sum(count),0) as count,coalesce(sum(incomplete),0) as incomplete,coalesce(sum(losses),0) as losses,
   coalesce(sum(ordered),0) as ordered,coalesce(sum(receipts),0) as receipts,coalesce(sum(refunds),0) as refunds,
   coalesce(sum(revenue_gross),0) as revenue_gross,coalesce(sum(revenue_incomplete),0) as revenue_incomplete,
   case when sum(revenue_incomplete)=0 then sum(revenue_vat) end as revenue_vat,
   case when sum(revenue_incomplete)=0 then sum(revenue_net) end as revenue_net,
   coalesce(sum(actual_costs),0) as actual_costs,coalesce(sum(estimated_costs),0) as estimated_costs,
   count(*) filter(where overhead_pending) as incomplete_shared,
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
  select date_trunc('week',order_day)::date as week,sum(revenue_gross) as gross,
   case when bool_and(revenue_net is not null) then sum(revenue_net) end as net,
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
 when 'overview' then jsonb_build_object('totals',(select to_jsonb(t) || to_jsonb(c) from totals t cross join cash c),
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
