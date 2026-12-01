-- Additive upgrade for the dedicated Preview database. Keep old identifiers and templates.
lock table public.orders in share row exclusive mode;
create sequence drop_private.order_number_seq;
revoke all on sequence drop_private.order_number_seq from public, anon, authenticated;
grant usage on sequence drop_private.order_number_seq to service_role;
alter table public.orders add column order_number text;
create function drop_private.format_order_number(p_store text, p_number bigint)
returns text language sql immutable set search_path = ''
as $$
 select case p_store when 'cleanpro' then 'CP' when 'gardenpro' then 'GP' else 'OR' end
  || '-' || lpad(p_number::text, greatest(6, length(p_number::text)), '0')
$$;
revoke all on function drop_private.format_order_number(text,bigint) from public, anon, authenticated;
grant execute on function drop_private.format_order_number(text,bigint) to service_role;

with numbered as (
 select id, row_number() over (order by created_at, id) as number from public.orders
)
update public.orders o set order_number = drop_private.format_order_number(o.store_id,n.number)
from numbered n where o.id=n.id;
select setval('drop_private.order_number_seq', greatest(count(*),1), count(*)>0) from public.orders;
alter table public.orders alter column order_number set not null, add unique (order_number);

create function drop_private.assign_order_number()
returns trigger language plpgsql set search_path = ''
as $$
declare
 prefix text;
 serial bigint;
begin
 if tg_op='INSERT' then
  select c.order_prefix into prefix from drop_private.store_communication c where c.store_id=new.store_id;
  serial := nextval('drop_private.order_number_seq');
  new.order_number := coalesce(prefix || '-' || lpad(serial::text,greatest(6,length(serial::text)),'0'),
   drop_private.format_order_number(new.store_id,serial));
 elsif new.order_number is distinct from old.order_number then
  raise sqlstate 'PT422' using message='Order number is immutable';
 end if;
 return new;
end $$;
revoke all on function drop_private.assign_order_number() from public, anon, authenticated;
create trigger drop_order_number before insert or update of order_number on public.orders
 for each row execute function drop_private.assign_order_number();

create or replace function public.drop_search_orders(p_search text)
returns setof public.orders language sql stable security invoker set search_path = ''
as $$
 select o.* from public.orders o
 where (p_search ~ '^[A-Fa-f0-9-]{1,36}$'
  and (o.id::text like '%' || lower(p_search) || '%' or o.source_order_number::text like '%' || lower(p_search) || '%'))
 or (upper(p_search) ~ '^[A-Z]{2,6}(-[0-9]{0,19})?$' and o.order_number like upper(p_search) || '%')
$$;

create table drop_private.store_communication (
 store_id text primary key references public.stores(id),
 revision integer not null default 0,
 brand_name text not null,
 order_prefix text unique,
 tagline text,
 color text not null,
 accent text not null default '#e6f4ee',
 review_url text,
 logo text,
 email text,
 phone text,
 website text,
 images jsonb not null default '{}',
 automatic text[] not null default '{order_recorded,payment_confirmed,shipment_dispatched,order_delivered,order_cancelled,payment_refunded}'
);
alter table drop_private.store_communication enable row level security;
revoke all on drop_private.store_communication from public, anon, authenticated;
grant select on drop_private.store_communication to authenticated;
grant select (store_id,order_prefix) on drop_private.store_communication to service_role;
create policy admin_read_store_communication on drop_private.store_communication
 for select to authenticated using ((select drop_private.drop_is_admin()));

insert into drop_private.store_communication(store_id, brand_name, order_prefix, tagline, color, accent, website, images)
select id, name, 'CP', 'Pielęgnacja domu i otoczenia', '#123e30', '#e6f4ee', 'https://cleanpro-ten.vercel.app/kontakt.html',
 jsonb_build_object(
 'basic',cp||'product_set.jpg','plus',cp||'product_set.jpg','premium',cp||'package_set.jpg',
 'spare-brush',cp||'replaceable_brush.jpg','heavy-brush',cp||'brush_closeup.jpg','extra-heads',cp||'brush_heads.jpg')
from public.stores cross join (values('https://raw.githubusercontent.com/Marek775/CleanPro/9008f1a699f8d582bc4c3d3aba1c9d8371c65744/assets/mail-v22/')) as assets(cp)
where id='cleanpro'
union all
select id, name, 'GP', 'Pielęgnacja ogrodu i trawnika', '#426b35', '#edf6e9', 'https://garden-pro-three.vercel.app/',
 jsonb_build_object(
 'gp-1',gp||'nasiona.jpg','gp-2',gp||'532A2AFF-9F28-480C-9A8D-8FF23BB9092F.png','gp-3',gp||'aerator.jpg',
 'gp-4',gp||'623BFE7F-E203-42B7-86D4-46443D5949C2.png','gp-5',gp||'zraszacz.jpg','gp-6',gp||'623BFE7F-E203-42B7-86D4-46443D5949C2.png')
from public.stores cross join (values('https://raw.githubusercontent.com/Marek775/garden-pro/c3b0ecf5e18da90bda69bef08ba6f0bbd2977ce2/assets/')) as assets(gp)
where id='gardenpro';

create function public.drop_communication_settings(p_store_id text)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select jsonb_build_object('store_id',s.id,'brand_name',s.name,'revision',0,'color','#123e30','accent','#e6f4ee','automatic','[]'::jsonb,'images','{}'::jsonb)
  || coalesce(to_jsonb(c),'{}'::jsonb)
  || jsonb_build_object('email',c.email,'fallback_email',f.support_email)
 from public.stores s
 left join drop_private.store_communication c on c.store_id=s.id
 left join drop_private.store_fulfillment_settings f on f.store_id=s.id
 where s.id=p_store_id
$$;

create function drop_private.save_communication(p_store_id text,p_revision integer,p_settings jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare
 brand text := btrim(p_settings->>'brand_name');
 main_color text := p_settings->>'color';
 accent_color text := p_settings->>'accent';
 prefix text := nullif(upper(btrim(p_settings->>'order_prefix')),'');
 tagline_text text := nullif(btrim(p_settings->>'tagline'),'');
 review_link text := nullif(btrim(p_settings->>'review_url'),'');
 logo_url text := nullif(btrim(p_settings->>'logo'),'');
 email_address text := nullif(btrim(p_settings->>'email'),'');
 phone_number text := nullif(btrim(p_settings->>'phone'),'');
 site_url text := nullif(btrim(p_settings->>'website'),'');
 pictures jsonb := p_settings->'images';
 auto_events text[];
 url_pattern constant text := '^https://[a-zA-Z0-9.-]+([/?#][^[:space:]<>]*|$)';
begin
 if not drop_private.drop_is_admin() then raise sqlstate '42501' using message='Access denied'; end if;
 if jsonb_typeof(p_settings) is distinct from 'object' or jsonb_typeof(pictures) is distinct from 'object'
  or jsonb_typeof(p_settings->'automatic') is distinct from 'array' or p_revision is null then
  raise sqlstate 'PT422' using message='Invalid communication settings';
 end if;
 if brand is null or length(brand) not between 1 and 80 or brand ~ '[[:cntrl:]<>]'
  or main_color is null or main_color !~ '^#[0-9a-fA-F]{6}$'
  or accent_color is null or accent_color !~ '^#[0-9a-fA-F]{6}$'
  or prefix !~ '^[A-Z]{2,6}$' or length(tagline_text)>100 or tagline_text ~ '[[:cntrl:]<>]'
  or length(review_link)>1000 or review_link !~ url_pattern
  or (p_store_id='cleanpro' and prefix is distinct from 'CP')
  or (p_store_id='gardenpro' and prefix is distinct from 'GP')
  or length(logo_url)>1000 or logo_url !~ url_pattern
  or length(site_url)>1000 or site_url !~ url_pattern
  or length(email_address)>254 or email_address !~* '^[a-z0-9._%+-]+@[a-z0-9.-]+[.][a-z]{2,}$'
  or phone_number !~ '^[+]?[0-9 ()-]{5,30}$'
  or jsonb_array_length(p_settings->'automatic')>6
  or (select count(*) from jsonb_each(pictures))>50
  or exists(select from jsonb_each_text(pictures) i where i.key !~ '^[a-zA-Z0-9_-]{1,80}$'
   or i.value is null or length(i.value)>1000 or i.value !~ url_pattern) then
  raise sqlstate 'PT422' using message='Invalid communication settings';
 end if;
 select coalesce(array_agg(distinct e),'{}') into auto_events from jsonb_array_elements_text(p_settings->'automatic') e;
 if array_position(auto_events,null) is not null
  or not auto_events <@ array['order_recorded','payment_confirmed','shipment_dispatched','order_delivered','order_cancelled','payment_refunded'] then
  raise sqlstate 'PT422' using message='Invalid automatic events';
 end if;
 perform 1 from public.stores where id=p_store_id for no key update;
 if not found then raise sqlstate 'PT404' using message='Store not found'; end if;
 if coalesce((select revision from drop_private.store_communication where store_id=p_store_id),0) <> p_revision then
  raise sqlstate 'PT409' using message='Communication settings have changed';
 end if;
 insert into drop_private.store_communication(store_id,revision,brand_name,order_prefix,tagline,color,accent,review_url,logo,email,phone,website,images,automatic)
 values(p_store_id,p_revision+1,brand,prefix,tagline_text,main_color,accent_color,review_link,logo_url,email_address,phone_number,site_url,pictures,auto_events)
 on conflict(store_id) do update set revision=excluded.revision,brand_name=excluded.brand_name,order_prefix=excluded.order_prefix,
  tagline=excluded.tagline,color=excluded.color,accent=excluded.accent,review_url=excluded.review_url,
  logo=excluded.logo,email=excluded.email,phone=excluded.phone,website=excluded.website,images=excluded.images,automatic=excluded.automatic;
end $$;

create function public.drop_save_communication(p_store_id text,p_revision integer,p_settings jsonb)
returns void language sql security invoker set search_path = ''
as $$ select drop_private.save_communication(p_store_id,p_revision,p_settings) $$;
revoke all on function public.drop_communication_settings(text), public.drop_save_communication(text,integer,jsonb),
 drop_private.save_communication(text,integer,jsonb) from public, anon;
grant execute on function public.drop_communication_settings(text), public.drop_save_communication(text,integer,jsonb),
 drop_private.save_communication(text,integer,jsonb) to authenticated;

alter table drop_private.customer_mail_previews drop constraint customer_mail_previews_event_check,
 add check (event in ('order_recorded','payment_confirmed','shipment_dispatched','order_delivered','order_cancelled','payment_refunded')),
 add column template_data jsonb;
alter table drop_private.customer_mail_queue drop constraint customer_mail_queue_template_version_check,
 add check (template_version in (2,3,4)), add column template_data jsonb, add column rendered_html text,
 add check ((template_version=4)=(template_data is not null));

create function drop_private.snapshot_mail_v22()
returns trigger language plpgsql set search_path = ''
as $$
declare
 ord public.orders%rowtype;
 brand jsonb;
begin
 select * into strict ord from public.orders where id=new.order_id;
 select jsonb_build_object('name',s.brand_name,'color',s.color,'accent',s.accent,'tagline',s.tagline,'review',s.review_url,'logo',s.logo,'email',coalesce(s.email,f.support_email),
  'phone',s.phone,'website',s.website,'images',s.images)
 into brand from drop_private.store_communication s
 left join drop_private.store_fulfillment_settings f using(store_id)
 where s.store_id=ord.store_id;
 new.template_data := jsonb_build_object(
  'event',new.event,'number',ord.order_number,'payment',ord.payment_status,'method',ord.checkout_payment_method,
  'fulfillment',ord.fulfillment_status,'occurred_at',new.created_at,
  'carrier',ord.shipping_carrier,'tracking',ord.tracking_number,
  'shipping',ord.shipping_grosz,'fee',ord.fee_grosz,'discount',ord.discount_grosz,'total',ord.total_grosz,
  'brand',coalesce(brand,jsonb_build_object('name',new.sender_name))) ||
  (select jsonb_build_object('subtotal',sum(i.unit_grosz*i.quantity),
    'items',coalesce(jsonb_agg(jsonb_build_object('sku',i.sku,'name',i.name,'unit',i.unit_grosz,'quantity',i.quantity)
     order by i.sku,i.id),'[]'::jsonb)) from public.order_items i where i.order_id=ord.id);
 return new;
end $$;
revoke all on function drop_private.snapshot_mail_v22() from public, anon, authenticated;
create trigger drop_snapshot_mail_v22 before insert on drop_private.customer_mail_previews
 for each row execute function drop_private.snapshot_mail_v22();

-- Old clients continue to receive the same two event types and the original text contract.
create or replace function public.drop_order_mail_previews(p_order_id uuid)
returns table(event text,created_at timestamptz,sender_name text,recipient_email text,subject text,body text)
language sql stable security invoker set search_path = ''
as $$
 select m.event,m.created_at,m.sender_name,m.recipient_email,m.subject,m.body
 from drop_private.customer_mail_previews m where m.order_id=p_order_id and m.event in ('order_recorded','shipment_dispatched')
 order by m.created_at,m.event
$$;
create function public.drop_communication_previews(p_order_id uuid)
returns setof drop_private.customer_mail_previews language sql stable security invoker set search_path = ''
as $$
 select m.* from drop_private.customer_mail_previews m where m.order_id=p_order_id order by m.created_at,m.event
$$;

create function public.drop_enqueue_customer_mail_v22(p_order_id uuid,p_event text,p_sender_address text)
returns boolean language sql security invoker set search_path = ''
as $$
 with added as (
  insert into drop_private.customer_mail_queue(order_id,store_id,event,recipient,sender,subject,body,template_version,template_data)
  select m.order_id,o.store_id,m.event,'akcesoriapro@gmail.com',
   regexp_replace(coalesce(m.template_data->'brand'->>'name',m.sender_name),'[^[:alnum:] ._-]','','g') ||
    ' <' || p_sender_address || '>',
   '[TEST] ' || m.subject,'Wiadomość testowa z Drop Admin.' || E'\n\n' || m.body,
   case when m.template_data is null then 3 else 4 end,m.template_data
  from drop_private.customer_mail_previews m join public.orders o on o.id=m.order_id
  where m.order_id=p_order_id and m.event=p_event
  on conflict(order_id,event) do nothing returning id
 )
 select exists(select from added) or exists(select from drop_private.customer_mail_previews m
  where m.order_id=p_order_id and m.event=p_event)
$$;
revoke all on function public.drop_enqueue_customer_mail_v22(uuid,text,text) from public, anon, authenticated;
grant execute on function public.drop_enqueue_customer_mail_v22(uuid,text,text) to service_role;

create function drop_private.auto_enqueue_mail_v22()
returns trigger language plpgsql set search_path = ''
as $$
begin
 if new.recipient_email is not null and exists (select from drop_private.delivery_details d where d.order_id=new.order_id)
 and exists (
  select from public.orders o join drop_private.store_communication c on c.store_id=o.store_id
  where o.id=new.order_id and new.event=any(c.automatic)
 ) then
  perform public.drop_enqueue_customer_mail_v22(new.order_id,new.event,'onboarding@resend.dev');
 end if;
 return new;
end $$;
revoke all on function drop_private.auto_enqueue_mail_v22() from public, anon, authenticated;
create trigger drop_auto_enqueue_mail_v22 after insert on drop_private.customer_mail_previews
 for each row execute function drop_private.auto_enqueue_mail_v22();

create function drop_private.capture_additional_mail_events()
returns trigger language plpgsql set search_path = ''
as $$
declare
 kind text;
 brand text;
 recipient text;
 event_name text;
begin
 select s.name into strict brand from public.stores s where s.id=new.store_id;
 select d.recipient->>'email' into recipient from drop_private.delivery_details d where d.order_id=new.id;
 for kind,event_name in
  select 'payment_confirmed','Płatność potwierdzona'
   where new.payment_status='paid' and old.payment_status is distinct from new.payment_status
  union all select 'payment_refunded','Zwrot środków'
   where new.payment_status='refunded' and old.payment_status is distinct from new.payment_status
  union all select 'order_delivered','Zamówienie dostarczone'
   where new.fulfillment_status='delivered' and old.fulfillment_status is distinct from new.fulfillment_status
  union all select 'order_cancelled','Zamówienie anulowane'
   where new.fulfillment_status='cancelled' and old.fulfillment_status is distinct from new.fulfillment_status
 loop
  insert into drop_private.customer_mail_previews(order_id,event,sender_name,recipient_email,subject,body)
  values(new.id,kind,brand,nullif(btrim(recipient),''),brand || ' · ' || event_name || ' · ' || new.order_number,
   event_name || ' · ' || new.order_number)
  on conflict(order_id,event) do nothing;
 end loop;
 return new;
end $$;
revoke all on function drop_private.capture_additional_mail_events() from public, anon, authenticated;
create trigger drop_capture_more_mail after update of fulfillment_status,payment_status on public.orders
 for each row when (new.fulfillment_status is distinct from old.fulfillment_status or new.payment_status is distinct from old.payment_status)
 execute function drop_private.capture_additional_mail_events();

create function drop_private.claim_mail(p_order_id uuid,p_event text,p_allow_v22 boolean,p_sender_address text)
returns setof drop_private.customer_mail_queue language plpgsql set search_path = ''
as $$
declare
 job drop_private.customer_mail_queue%rowtype;
 ts timestamptz := clock_timestamp();
begin
 select q.* into job from drop_private.customer_mail_queue q
 where q.order_id=p_order_id and q.event=p_event and (p_allow_v22 or q.template_version<4)
 and ((q.status in ('queued','retry') and q.next_attempt_at<=ts) or (q.status='sending' and q.lease_until<=ts))
 for update skip locked;
 if not found then return; end if;
 if job.status='sending' then
  update drop_private.customer_mail_attempts set finished_at=ts,outcome='interrupted',error_code='lease_expired'
  where queue_id=job.id and attempt=job.attempts;
 end if;
 if job.attempts>=4 or job.first_attempt_at + interval '23 hours' <= ts then
  update drop_private.customer_mail_queue set status='failed',lease_until=null where id=job.id;
  return;
 end if;
 update drop_private.customer_mail_queue q set status='sending',attempts=q.attempts+1,
  first_attempt_at=coalesce(q.first_attempt_at,ts),lease_until=ts+interval '90 seconds',
  sender=case when q.template_version=4 and q.attempts=0 and p_sender_address is not null
   then regexp_replace(q.sender,' <[^<>]*>$','') || ' <' || p_sender_address || '>' else q.sender end
 where q.id=job.id returning q.* into job;
 insert into drop_private.customer_mail_attempts(queue_id,attempt,started_at) values(job.id,job.attempts,ts);
 return next job;
end $$;

create or replace function public.drop_claim_customer_mail(p_order_id uuid,p_event text)
returns table(id uuid,recipient text,sender text,subject text,body text,attempt integer,template_version integer)
language sql security invoker set search_path = ''
as $$
 select q.id,q.recipient,q.sender,q.subject,q.body,q.attempts,q.template_version
 from drop_private.claim_mail(p_order_id,p_event,false,null) q
$$;
create function public.drop_claim_customer_mail_v22(p_order_id uuid,p_event text,p_sender_address text)
returns table(id uuid,recipient text,sender text,subject text,body text,attempt integer,template_version integer,template_data jsonb,rendered_html text)
language sql security invoker set search_path = ''
as $$
 select q.id,q.recipient,q.sender,q.subject,q.body,q.attempts,q.template_version,q.template_data,q.rendered_html
 from drop_private.claim_mail(p_order_id,p_event,true,p_sender_address) q
$$;
revoke all on function drop_private.claim_mail(uuid,text,boolean,text),
 public.drop_claim_customer_mail_v22(uuid,text,text) from public, anon, authenticated;
grant execute on function drop_private.claim_mail(uuid,text,boolean,text),
 public.drop_claim_customer_mail_v22(uuid,text,text) to service_role;

create index customer_mail_store_recent_idx on drop_private.customer_mail_queue(store_id,queued_at desc,id);
create index customer_mail_due_idx on drop_private.customer_mail_queue(next_attempt_at, id) where status in ('queued','retry');
create index customer_mail_lease_idx on drop_private.customer_mail_queue(lease_until, id) where status='sending';

create function public.drop_communication_due()
returns table(order_id uuid,event text)
language sql stable security invoker set search_path = ''
as $$
 select q.order_id,q.event from drop_private.customer_mail_queue q
 where q.template_version=4 and ((q.status in ('queued','retry') and q.next_attempt_at<=now())
  or (q.status='sending' and q.lease_until<=now()))
 order by q.queued_at,q.id limit 1
$$;

create function public.drop_communication_history(p_store_id text)
returns table(order_id uuid,order_number text,event text,status text,recipient text,queued_at timestamptz,sent_at timestamptz,
 attempts integer,last_error text,provider_id uuid,template_version integer,can_retry boolean)
language sql stable security invoker set search_path = ''
as $$
 select q.order_id,o.order_number,q.event,q.status,q.recipient,q.queued_at,q.sent_at,q.attempts,
  a.error_code,q.provider_id,q.template_version,
  q.status='failed' and q.provider_id is null and q.attempts between 1 and 3 and q.attempts=(
   select count(*) from drop_private.customer_mail_attempts prior where prior.queue_id=q.id
   and prior.finished_at is not null and prior.outcome in ('failed','retry') and left(prior.error_code,6)='quota_'
  )
 from drop_private.customer_mail_queue q join public.orders o on o.id=q.order_id
 left join drop_private.customer_mail_attempts a on a.queue_id=q.id and a.attempt=q.attempts
 where q.store_id=p_store_id order by q.queued_at desc,q.id limit 50
$$;
revoke all on function public.drop_communication_previews(uuid),public.drop_communication_due(),public.drop_communication_history(text)
 from public, anon;
grant execute on function public.drop_communication_previews(uuid),public.drop_communication_due(),public.drop_communication_history(text)
 to authenticated;

create function public.drop_communication_stats(p_store_id text)
returns table(event text,total bigint,active bigint,sent bigint,failed bigint)
language sql stable security invoker set search_path = ''
as $$
 select q.event,count(*),count(*) filter (where q.status in ('queued','retry','sending')),
  count(*) filter (where q.status='sent'),count(*) filter (where q.status='failed')
 from drop_private.customer_mail_queue q where q.store_id=p_store_id group by q.event
$$;
create function public.drop_communication_examples(p_store_id text,p_event text)
returns table(order_id uuid,order_number text,template_data jsonb)
language sql stable security invoker set search_path = ''
as $$
 select m.order_id,o.order_number,m.template_data from drop_private.customer_mail_previews m
 join public.orders o on o.id=m.order_id
 where o.store_id=p_store_id and m.event=p_event and m.template_data is not null
 order by m.created_at desc,m.order_id limit 20
$$;
revoke all on function public.drop_communication_stats(text),public.drop_communication_examples(text,text) from public, anon;
grant execute on function public.drop_communication_stats(text),public.drop_communication_examples(text,text) to authenticated;

create or replace function public.drop_create_cleanpro_test_order_with_delivery(
 p_request_id uuid,p_items jsonb,p_delivery text,p_payment text,p_coupon text,
 p_expected_total_grosz bigint,p_recipient jsonb
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
 receipt jsonb;
 saved_recipient jsonb;
 order_ref uuid;
 expected_keys text[];
begin
 expected_keys := case p_delivery
  when 'locker' then array['name','email','phone','lockerCode']
  when 'courier' then array['name','email','phone','street','postalCode','city'] end;
 if expected_keys is null or jsonb_typeof(p_recipient) is distinct from 'object'
  or not (p_recipient ?& expected_keys) or p_recipient - expected_keys <> '{}'::jsonb then
  raise sqlstate 'PT400' using message = 'Invalid recipient';
 end if;
 if exists (select 1 from jsonb_each(p_recipient) f(key,value)
  where jsonb_typeof(f.value) <> 'string' or length(btrim(f.value #>> '{}')) = 0
   or (f.value #>> '{}') ~ '[[:cntrl:]]'
   or length(f.value #>> '{}') > case f.key when 'email' then 254 when 'street' then 140
     when 'name' then 100 when 'city' then 100 when 'postalCode' then 6 else 24 end
 ) or p_recipient->>'email' !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
   or p_recipient->>'phone' !~ '^[+]?[0-9][0-9 ()-]{6,22}$'
   or (p_delivery = 'locker' and p_recipient->>'lockerCode' !~ '^[A-Z0-9-]{3,24}$')
   or (p_delivery = 'courier' and p_recipient->>'postalCode' !~ '^[0-9]{2}-[0-9]{3}$') then
  raise sqlstate 'PT400' using message = 'Invalid recipient';
 end if;

 receipt := public.drop_create_cleanpro_test_order(p_request_id,p_items,p_delivery,p_payment,
  p_coupon,p_expected_total_grosz);
 order_ref := (receipt->>'orderId')::uuid;
 insert into drop_private.delivery_details(order_id,recipient) values (order_ref,p_recipient)
 on conflict (order_id) do nothing;
 select d.recipient into strict saved_recipient from drop_private.delivery_details d where d.order_id=order_ref;
 if saved_recipient is distinct from p_recipient then
  raise sqlstate 'PT409' using message = 'Idempotency conflict';
 end if;
 return receipt || jsonb_build_object('orderNumber',(select o.order_number from public.orders o where o.id=order_ref));
end
$$;

create or replace function drop_checkout_private.garden_checkout(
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
 return jsonb_build_object('orderId',order_ref,'sourceOrderNumber',p_source_order_number,'totalGrosz',total,
  'orderNumber',(select o.order_number from public.orders o where o.id=order_ref));
end $$;

create function public.drop_freeze_customer_mail_v22(p_id uuid,p_attempt integer,p_subject text,p_body text,p_html text)
returns boolean language sql security invoker set search_path = ''
as $$
 with frozen as (
  update drop_private.customer_mail_queue q
  set subject=p_subject,body=p_body,rendered_html=p_html
  where q.id=p_id and q.attempts=p_attempt and q.status='sending' and q.template_version=4 and q.rendered_html is null
   and octet_length(p_subject) between 1 and 500 and octet_length(p_body) between 1 and 100000
   and octet_length(p_html) between 1 and 300000
  returning q.id
 )
 select exists(select from frozen)
$$;
revoke all on function public.drop_freeze_customer_mail_v22(uuid,integer,text,text,text) from public, anon, authenticated;
grant execute on function public.drop_freeze_customer_mail_v22(uuid,integer,text,text,text) to service_role;

create function public.drop_dispatch_work_queue_v22(
 p_store_id text,p_new_page integer,p_shipping_page integer,p_ready_page integer,p_cases_page integer
)
returns jsonb language sql stable security invoker set search_path = ''
as $$
 select coalesce(jsonb_agg(g.item || jsonb_build_object('orders',coalesce((
  select jsonb_agg(j.item || jsonb_build_object('order_number',o.order_number) order by j.idx)
  from jsonb_array_elements(g.item->'orders') with ordinality j(item,idx)
  join public.orders o on o.id=(j.item->>'order_id')::uuid
 ),'[]'::jsonb)) order by g.idx),'[]'::jsonb)
 from jsonb_array_elements(public.drop_dispatch_work_queue(p_store_id,p_new_page,p_shipping_page,p_ready_page,p_cases_page))
 with ordinality g(item,idx)
$$;
revoke all on function public.drop_dispatch_work_queue_v22(text,integer,integer,integer,integer) from public, anon;
grant execute on function public.drop_dispatch_work_queue_v22(text,integer,integer,integer,integer) to authenticated;
