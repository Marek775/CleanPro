-- Dedicated testing database. All fixtures roll back.
begin;
select set_config('drop.settings_admin',gen_random_uuid()::text,true),
 set_config('drop.settings_clean',gen_random_uuid()::text,true),
 set_config('drop.settings_garden',gen_random_uuid()::text,true);
insert into auth.users(id) values(current_setting('drop.settings_admin')::uuid);
insert into drop_private.admins(user_id) values(current_setting('drop.settings_admin')::uuid);
insert into public.stores(id,name) values
 (current_setting('drop.settings_clean'),'Test CleanPro'),(current_setting('drop.settings_garden'),'Test GardenPro');
insert into public.orders(store_id,total_grosz) values(current_setting('drop.settings_clean'),100);

select set_config('request.jwt.claim.sub',current_setting('drop.settings_admin'),true);
set local role authenticated;
do $$
declare
 clean text := current_setting('drop.settings_clean');
 garden text := current_setting('drop.settings_garden');
 cfg jsonb;
begin
 if public.drop_store_fulfillment_settings(clean) is distinct from '{"revision":0}'::jsonb then
  raise exception 'Wrong defaults for new store';
 end if;
 perform public.drop_save_store_fulfillment_settings(clean,0,'supplier',' InPost ',E'Nadawca\nTestowa 1',
  'Zwroty Testowa 2','clean@example.invalid');
 -- A retry from the same stale revision is harmless when the submitted data matches.
 perform public.drop_save_store_fulfillment_settings(clean,0,'supplier','InPost',E'Nadawca\nTestowa 1',
  'Zwroty Testowa 2','clean@example.invalid');
 perform public.drop_save_store_fulfillment_settings(garden,0,'self','DPD','Nadawca Garden',null,'garden@example.invalid');
 cfg := public.drop_store_fulfillment_settings(clean);
 if not cfg @> jsonb_build_object('shipping_source','supplier','carrier','InPost','revision',1,
  'sender_address',E'Nadawca\nTestowa 1','return_address','Zwroty Testowa 2','support_email','clean@example.invalid',
  'updated_by',auth.uid())
 or not public.drop_store_fulfillment_settings(garden) @> '{"shipping_source":"self","carrier":"DPD","revision":1}'::jsonb then
  raise exception 'Store defaults were not normalized or isolated';
 end if;
 begin
  perform public.drop_save_store_fulfillment_settings(clean,0,'self','DPD',null,null,null);
  raise exception 'Stale changes overwrote saved settings';
 exception when sqlstate 'PT409' then null;
 end;
 begin
  perform public.drop_save_store_fulfillment_settings(garden,1,'self','DPD',null,null,'not-an-email');
  raise exception 'Bad email was accepted';
 exception when sqlstate 'PT422' then null;
 end;
 begin
  perform public.drop_save_store_fulfillment_settings(garden,1,'unknown','DPD',null,null,null);
  raise exception 'Bad shipping source was accepted';
 exception when sqlstate 'PT422' then null;
 end;
 perform public.drop_save_store_fulfillment_settings(garden,1,'','','','','');
 if not public.drop_store_fulfillment_settings(garden) @> '{"shipping_source":null,"carrier":null,"revision":2}'::jsonb
  or cfg is distinct from public.drop_store_fulfillment_settings(clean)
  or exists(select from public.orders where store_id=clean and (shipping_source is not null or shipping_carrier is not null))
  then raise exception 'Clearing store settings altered another store or changed an order'; end if;
end $$;
reset role;

select set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
set local role authenticated;
do $$
begin
 if public.drop_store_fulfillment_settings(current_setting('drop.settings_clean')) is not null
 or exists(select from drop_private.store_fulfillment_settings) then
  raise exception 'Store settings exposed to a non-admin';
 end if;
 begin
  perform public.drop_save_store_fulfillment_settings(current_setting('drop.settings_clean'),1,'self','Test',null,null,null);
  raise exception 'Non-admin write accepted';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;

do $$
begin
 if has_function_privilege('anon','public.drop_store_fulfillment_settings(text)','EXECUTE')
 or has_function_privilege('anon','public.drop_save_store_fulfillment_settings(text,integer,text,text,text,text,text)','EXECUTE')
 or has_table_privilege('authenticated','drop_private.store_fulfillment_settings','UPDATE') then
  raise exception 'Unsafe grants for store fulfillment settings';
 end if;
end $$;
select 'Store fulfillment settings: isolation, validation, retries and permissions passed' as result;
rollback;
