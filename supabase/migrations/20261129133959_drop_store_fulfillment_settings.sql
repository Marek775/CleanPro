create table drop_private.store_fulfillment_settings (
 store_id text primary key references public.stores(id),
 revision integer not null check(revision>0),
 shipping_source text check(shipping_source in ('self','supplier')),
 carrier text check(length(carrier)<=60),
 sender_address text check(length(sender_address)<=500),
 return_address text check(length(return_address)<=500),
 support_email text check(length(support_email)<=254),
 updated_at timestamptz not null,
 updated_by uuid not null
);
alter table drop_private.store_fulfillment_settings enable row level security;
revoke all on drop_private.store_fulfillment_settings from public,anon,authenticated;
grant select on drop_private.store_fulfillment_settings to authenticated;
create policy admin_read_store_fulfillment_settings on drop_private.store_fulfillment_settings for select
 to authenticated using ((select drop_private.drop_is_admin()));

create function public.drop_store_fulfillment_settings(p_store_id text)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select case when f.store_id is null then jsonb_build_object('revision',0) else to_jsonb(f) end
 from public.stores s left join drop_private.store_fulfillment_settings f on f.store_id=s.id
 where s.id=p_store_id
$$;
revoke all on function public.drop_store_fulfillment_settings(text) from public,anon;
grant execute on function public.drop_store_fulfillment_settings(text) to authenticated;

create function drop_private.save_store_fulfillment_settings(
 p_store_id text,p_revision integer,p_source text,p_carrier text,
 p_sender_address text,p_return_address text,p_support_email text
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
 current_settings drop_private.store_fulfillment_settings%rowtype;
 source text := nullif(btrim(p_source),'');
 carrier text := nullif(btrim(p_carrier),'');
 sender_address text := nullif(btrim(p_sender_address,E' \r\n\t'),'');
 return_address text := nullif(btrim(p_return_address,E' \r\n\t'),'');
 support_email text := nullif(btrim(p_support_email),'');
begin
 if not drop_private.drop_is_admin() then raise sqlstate '42501' using message='Access denied'; end if;
 if p_revision is null or p_revision<0 or source not in ('self','supplier')
  or length(carrier)>60 or length(sender_address)>500 or length(return_address)>500
  or length(support_email)>254 or carrier ~ '[[:cntrl:]]'
  or regexp_replace(concat(sender_address,return_address),E'[\r\n\t]','','g') ~ '[[:cntrl:]]'
  or support_email !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$'
  or support_email ~ '[[:cntrl:]]' then
  raise sqlstate 'PT422' using message='Invalid store settings';
 end if;

 -- Serialize settings changes, including the first save for an empty store.
 perform 1 from public.stores where id=p_store_id for no key update;
 if not found then raise sqlstate 'PT404' using message='Store not found'; end if;
 select f.* into current_settings from drop_private.store_fulfillment_settings f where f.store_id=p_store_id;
 if (current_settings.shipping_source,current_settings.carrier,current_settings.sender_address,
     current_settings.return_address,current_settings.support_email)
  is not distinct from (source,carrier,sender_address,return_address,support_email) then return; end if;
 if coalesce(current_settings.revision,0)<>p_revision then
  raise sqlstate 'PT409' using message='Store settings have changed';
 end if;

 insert into drop_private.store_fulfillment_settings(
  store_id,revision,shipping_source,carrier,sender_address,return_address,support_email,updated_at,updated_by
 )
 values(p_store_id,p_revision+1,source,carrier,sender_address,return_address,support_email,clock_timestamp(),auth.uid())
 on conflict(store_id) do update set revision=excluded.revision,shipping_source=excluded.shipping_source,
  carrier=excluded.carrier,sender_address=excluded.sender_address,return_address=excluded.return_address,
  support_email=excluded.support_email,updated_at=excluded.updated_at,updated_by=excluded.updated_by;
end $$;
revoke all on function drop_private.save_store_fulfillment_settings(text,integer,text,text,text,text,text) from public,anon;
grant execute on function drop_private.save_store_fulfillment_settings(text,integer,text,text,text,text,text) to authenticated;

create function public.drop_save_store_fulfillment_settings(
 p_store_id text,p_revision integer,p_source text,p_carrier text,
 p_sender_address text,p_return_address text,p_support_email text
)
returns void language sql security invoker set search_path = ''
as $$
 select drop_private.save_store_fulfillment_settings(
  p_store_id,p_revision,p_source,p_carrier,p_sender_address,p_return_address,p_support_email
 )
$$;
revoke all on function public.drop_save_store_fulfillment_settings(text,integer,text,text,text,text,text) from public,anon;
grant execute on function public.drop_save_store_fulfillment_settings(text,integer,text,text,text,text,text) to authenticated;
