-- This ledger records previews. It has no mail transport or credentials.
create table drop_private.customer_mail_previews (
 order_id uuid not null references public.orders(id) on delete cascade,
 event text not null check (event in ('order_recorded','shipment_dispatched')),
 created_at timestamptz not null default clock_timestamp(),
 sender_name text not null,
 recipient_email text,
 subject text not null,
 body text not null,
 primary key(order_id,event)
);
alter table drop_private.customer_mail_previews enable row level security;
revoke all on drop_private.customer_mail_previews from public,anon,authenticated;
grant select on drop_private.customer_mail_previews to authenticated;
create policy admin_read_customer_mail on drop_private.customer_mail_previews for select to authenticated
 using ((select drop_private.drop_is_admin()));

create function drop_private.capture_customer_mail(p_order_id uuid,p_event text,p_email text)
returns void language plpgsql set search_path = ''
as $$
declare
 ord public.orders%rowtype;
 brand text;
 ref text;
 subject text;
 body text;
 items text;
 payment_line text;
 tracking_page text;
begin
 select * into strict ord from public.orders where id=p_order_id;
 select name into strict brand from public.stores where id=ord.store_id;
 ref := coalesce(ord.source_order_number,ord.id)::text;

 if p_event='order_recorded' then
  select string_agg(i.name||' × '||i.quantity, E'\n' order by i.sku)
   into items from public.order_items i where i.order_id=ord.id;
  payment_line := case ord.payment_status
   when 'paid' then 'Płatność potwierdzona.'
   when 'pending' then 'Oczekujemy na potwierdzenie płatności.'
   when 'failed' then 'Płatność nie powiodła się.'
   when 'refunded' then 'Płatność została zwrócona.'
  end;
  subject := brand||' · Zamówienie '||ref;
  body := concat_ws(E'\n','Dzień dobry,','','przyjęliśmy zamówienie '||ref||' w sklepie '||brand||'.',
   '',items,'Łącznie: '||replace(to_char(ord.total_grosz::numeric/100,'FM999999999999999990.00'),'.',',')||' zł.',
   payment_line,'','Zespół '||brand);
 elsif p_event='shipment_dispatched' then
  tracking_page := case lower(btrim(ord.shipping_carrier))
   when 'inpost' then 'https://inpost.pl/sledzenie-przesylek'
   when 'dpd' then 'https://www.dpd.com/pl/pl/obsluga-klienta/zarzadzaj-przesylka-dpd-polska/'
  end;
  subject := brand||' · Paczka nadana · '||ref;
  body := concat_ws(E'\n','Dzień dobry,','','nadaliśmy paczkę z zamówieniem '||ref||'.','',
   'Przewoźnik: '||ord.shipping_carrier,'Numer śledzenia: '||ord.tracking_number,
   'Status przesyłki sprawdzisz na stronie przewoźnika, wpisując numer śledzenia.',tracking_page,'','Zespół '||brand);
 else
  raise exception 'Unknown customer mail event';
 end if;

 insert into drop_private.customer_mail_previews(order_id,event,sender_name,recipient_email,subject,body)
 values(ord.id,p_event,brand,nullif(btrim(p_email),''),subject,body)
 on conflict(order_id,event) do nothing;
end $$;
revoke all on function drop_private.capture_customer_mail(uuid,text,text) from public,anon,authenticated;

-- Delivery details are inserted after the order, the catalog lines and the
-- canonical total. Existing orders without a delivery record have no draft.
create function drop_private.capture_checkout_mail()
returns trigger language plpgsql set search_path = ''
as $$
begin
 perform drop_private.capture_customer_mail(new.order_id,'order_recorded',new.recipient->>'email');
 return new;
end $$;
revoke all on function drop_private.capture_checkout_mail() from public,anon,authenticated;
create trigger drop_capture_checkout_mail after insert on drop_private.delivery_details
 for each row execute function drop_private.capture_checkout_mail();

create function drop_private.capture_dispatch_mail()
returns trigger language plpgsql set search_path = ''
as $$
begin
 perform drop_private.capture_customer_mail(new.id,'shipment_dispatched',
  (select d.recipient->>'email' from drop_private.delivery_details d where d.order_id=new.id));
 return new;
end $$;
revoke all on function drop_private.capture_dispatch_mail() from public,anon,authenticated;
create trigger drop_capture_dispatch_mail after update of fulfillment_status on public.orders
 for each row when(new.fulfillment_status='shipped' and old.fulfillment_status is distinct from new.fulfillment_status)
 execute function drop_private.capture_dispatch_mail();

create function public.drop_order_mail_previews(p_order_id uuid)
returns table(event text,created_at timestamptz,sender_name text,recipient_email text,subject text,body text)
language sql stable security invoker set search_path = ''
as $$
 select m.event,m.created_at,m.sender_name,m.recipient_email,m.subject,m.body
 from drop_private.customer_mail_previews m where m.order_id=p_order_id
 order by m.created_at, m.event
$$;
revoke all on function public.drop_order_mail_previews(uuid) from public,anon;
grant execute on function public.drop_order_mail_previews(uuid) to authenticated;
