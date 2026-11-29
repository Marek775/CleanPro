create function public.drop_search_orders(p_search text)
returns setof public.orders
language sql stable security invoker set search_path = ''
as $$
 select o.* from public.orders o
 where p_search ~ '^[A-Fa-f0-9-]{1,36}$' and o.id::text like '%' || lower(p_search) || '%'
$$;
revoke all on function public.drop_search_orders(text) from public,anon;
grant execute on function public.drop_search_orders(text) to authenticated;
