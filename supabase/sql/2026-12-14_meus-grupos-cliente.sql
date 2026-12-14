-- publicar: auto
-- Perfil do cliente (Meus passeios): o grupo de várias lanchas aparece num cartão só (Rodrigo 2026-12-14).
-- O cliente não lê anotacoes; esta função devolve só o código do grupo dos pedidos dele.
create or replace function public.meus_grupos()
returns table(pedido_id bigint, grupo text)
language sql stable security definer set search_path = public as $$
  select p.id, a.grupo::text
  from pedidos p join anotacoes a on a.bloqueio_id = p.bloqueio_id
  where p.cliente = auth.uid() and a.grupo is not null;
$$;
revoke all on function public.meus_grupos() from public, anon;
grant execute on function public.meus_grupos() to authenticated, service_role;
