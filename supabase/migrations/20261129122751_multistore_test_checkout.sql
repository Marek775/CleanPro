-- Dedicated test project. Storefronts supply their own checkout references.
alter table public.orders add column source_order_number uuid;
create unique index orders_store_source_number_idx on public.orders(store_id,source_order_number);
update public.orders o set source_order_number=r.request_id
from drop_private.checkout_requests r where r.order_id=o.id and r.store_id='cleanpro' and o.store_id=r.store_id;

create function drop_private.set_cleanpro_source_number()
returns trigger language plpgsql set search_path = ''
as $$
begin
 update public.orders set source_order_number=new.request_id
 where id=new.order_id and store_id='cleanpro' and source_order_number is null;
 return new;
end $$;
revoke all on function drop_private.set_cleanpro_source_number() from public,anon,authenticated;
create trigger drop_cleanpro_source_number after update of order_id on drop_private.checkout_requests
 for each row when (new.store_id='cleanpro' and new.order_id is not null and old.order_id is null)
 execute function drop_private.set_cleanpro_source_number();

create or replace function public.drop_search_orders(p_search text)
returns setof public.orders
language sql stable security invoker set search_path = ''
as $$
 select o.* from public.orders o
 where p_search ~ '^[A-Fa-f0-9-]{1,36}$'
 and (o.id::text like '%' || lower(p_search) || '%'
  or o.source_order_number::text like '%' || lower(p_search) || '%')
$$;

insert into drop_private.catalog(store_id,sku,name,unit_grosz,active) values
 ('gardenpro','gp-1','Nasiona trawy regeneracyjne',8900,true),
 ('gardenpro','gp-2','Nawóz do trawnika 3 w 1',10900,true),
 ('gardenpro','gp-3','Aerator ręczny do trawnika',17900,true),
 ('gardenpro','gp-4','Zestaw Regeneracji Trawnika',14900,true),
 ('gardenpro','gp-5','Zraszacz oszczędzający wodę',12900,true),
 ('gardenpro','gp-6','Zestaw pielęgnacyjny Garden Pro',24900,true);

-- The GardenPro credential authorizes only this fixed test checkout. It cannot
-- select rows, impersonate another store, or call an administrative operation.
create schema drop_checkout_private;
revoke all on schema drop_checkout_private from public,anon,authenticated;
grant usage on schema drop_checkout_private to anon;
create table drop_checkout_private.garden_checkout_credential (
 singleton boolean primary key default true check (singleton),
 secret_digest bytea not null check (octet_length(secret_digest)=32)
);
alter table drop_checkout_private.garden_checkout_credential enable row level security;
revoke all on drop_checkout_private.garden_checkout_credential from public,anon,authenticated;

create function drop_checkout_private.garden_checkout(
 p_secret text,p_source_order_number uuid,p_items jsonb,p_expected_total_grosz bigint
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
 request_key uuid;
 items jsonb;
 order_ref uuid;
 total bigint;
begin
 if p_secret is null or p_secret !~ '^[a-f0-9]{64}$' or not exists (
  select from drop_checkout_private.garden_checkout_credential
  where secret_digest=sha256(convert_to(p_secret,'UTF8'))
 ) then
  raise sqlstate 'PT403' using message='Checkout credential rejected';
 end if;
 if p_source_order_number is null or jsonb_typeof(p_items) is distinct from 'array'
  or p_expected_total_grosz is null or p_expected_total_grosz<=0 then
  raise sqlstate 'PT422' using message='Invalid checkout';
 end if;
 if jsonb_array_length(p_items) not between 1 and 6 or exists (
  select from jsonb_array_elements(p_items) i
  where jsonb_typeof(i) is distinct from 'object'
   or i <> jsonb_build_object('sku',i->'sku','quantity',i->'quantity')
   or coalesce(i->>'sku','') !~ '^gp-[1-6]$'
   or jsonb_typeof(i->'quantity') is distinct from 'number'
   or coalesce(i->>'quantity','') !~ '^[1-9][0-9]?$'
 ) or (select count(distinct i->>'sku') from jsonb_array_elements(p_items) i) <> jsonb_array_length(p_items) then
  raise sqlstate 'PT422' using message='Invalid checkout items';
 end if;
 select jsonb_agg(i order by i->>'sku') into items from jsonb_array_elements(p_items) i;
 request_key := left(encode(sha256(convert_to('gardenpro:'||p_source_order_number,'UTF8')),'hex'),32)::uuid;

 if exists(select from drop_private.checkout_requests r where r.request_id=request_key and
  (r.store_id<>'gardenpro' or r.payload<>items)) then
  raise sqlstate 'PT409' using message='Conflicting checkout retry';
 end if;
 begin
  order_ref := public.drop_create_order(request_key,'gardenpro',items);
 exception when raise_exception then
  if sqlerrm='Idempotency conflict' then
   raise sqlstate 'PT409' using message='Conflicting checkout retry';
  end if;
  raise sqlstate 'PT422' using message='GardenPro checkout items unavailable';
 end;
 select total_grosz into strict total from public.orders where id=order_ref;
 if total<>p_expected_total_grosz then
  raise sqlstate 'PT412' using message='Price changed';
 end if;
 update public.orders set source_order_number=p_source_order_number,checkout_delivery='courier',
  shipping_grosz=0,fee_grosz=0,discount_grosz=0 where id=order_ref and source_order_number is null;
 insert into drop_private.delivery_details(order_id,recipient)
 values(order_ref,'{"name":"Odbiorca testowy GardenPro","email":"gardenpro@example.invalid","phone":"000000000","street":"Ulica Testowa 1","postalCode":"00-000","city":"Miasto Testowe"}')
 on conflict(order_id) do nothing;
 return jsonb_build_object('orderId',order_ref,'sourceOrderNumber',p_source_order_number,'totalGrosz',total);
end $$;
revoke all on function drop_checkout_private.garden_checkout(text,uuid,jsonb,bigint) from public,anon,authenticated;
grant execute on function drop_checkout_private.garden_checkout(text,uuid,jsonb,bigint) to anon;

create function public.drop_garden_test_checkout(
 p_secret text,p_source_order_number uuid,p_items jsonb,p_expected_total_grosz bigint
)
returns jsonb language sql security invoker set search_path = ''
as $$
 select drop_checkout_private.garden_checkout(p_secret,p_source_order_number,p_items,p_expected_total_grosz)
$$;
revoke all on function public.drop_garden_test_checkout(text,uuid,jsonb,bigint) from public,anon,authenticated;
grant execute on function public.drop_garden_test_checkout(text,uuid,jsonb,bigint) to anon;
