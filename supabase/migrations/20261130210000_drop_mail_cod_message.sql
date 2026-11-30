create or replace function drop_private.capture_customer_mail(p_order_id uuid,p_event text,p_email text)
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
   when 'pending' then case when ord.checkout_payment_method = 'cod' then 'Płatność przy odbiorze przesyłki.' else 'Oczekujemy na potwierdzenie płatności.' end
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
