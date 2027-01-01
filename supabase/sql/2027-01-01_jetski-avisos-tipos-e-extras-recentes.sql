-- publicar: auto
-- 01/01/2027, primeira venda real de jet ski (Felipe, pedido 306, jet ski depois):
-- 1) jetski_avisos só aceitava conf/vespera/cancel. As marcas 'cli' (contato ao cliente) e 'contatos' (contatos à empresa)
--    eram recusadas em silêncio, e o notificar reenviava o contato ao cliente a cada 15 min. Já corrigido no banco às 15h32 BRT; aqui fica registrado. Idempotente.
alter table public.jetski_avisos drop constraint if exists jetski_avisos_tipo_check;
alter table public.jetski_avisos add constraint jetski_avisos_tipo_check check (tipo = any (array['conf','vespera','cancel','cli','contatos']));

-- 2) alarme falso "pedido sem registro" do vigia: a ponte (sessão do operador) não lê jetski_extras/foto_urgentes (têm Pix).
--    Esta RPC devolve só id/pedido/status/tipo dos extras criados ou pagos desde p_desde, para os pedidos dados. Somente leitura, sem Pix, operador/admin.
create or replace function public.extras_recentes_pedidos(p_pedidos text, p_desde timestamptz)
returns table(tipo text, id bigint, pedido bigint, status text)
language plpgsql stable security definer set search_path = public as $$
declare ids bigint[];
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  ids := array(select x::bigint from unnest(string_to_array(regexp_replace(coalesce(p_pedidos,''), '[^0-9,]', '', 'g'), ',')) x where x <> '' limit 200);
  return query
    select 'jetski_extra'::text, j.id, j.pedido, j.status from public.jetski_extras j where j.pedido = any(ids) and (j.criado_em >= p_desde or j.pago_em >= p_desde)
    union all
    select 'foto_urgente'::text, f.id, f.pedido, f.status from public.foto_urgentes f where f.pedido = any(ids) and (f.criado_em >= p_desde or f.pago_em >= p_desde);
end $$;
revoke all on function public.extras_recentes_pedidos(text, timestamptz) from public, anon;
grant execute on function public.extras_recentes_pedidos(text, timestamptz) to authenticated, service_role;
