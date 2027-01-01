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

-- 3) Rodrigo 01/01/2027: no app ("Ver meus passeios"), a Búzios Jet Ski vê em cada aluguel o nome e o WhatsApp do cliente e do marinheiro,
--    o embarque, as pessoas e se é com instrutor ou pilotar sozinho. Só passeios de hoje em diante, só do dono do jet ski (ou admin). Nunca valores do cliente.
create or replace function public.jetski_passeio_contatos()
returns table(jetski uuid, data date, ini time, lancha text, cliente text, cliente_tel text, marinheiro text, marinheiro_tel text, embarque text, pessoas integer, solo boolean)
language sql stable security definer set search_path to 'public' as $$
  select u.jetski, u.data, u.ini, u.lancha,
    coalesce(nullif(trim(a.cliente),''), c.nome),
    coalesce(nullif(trim(a.telefone),''), c.whatsapp),
    m.nome, m.telefone,
    coalesce(a.embarque, p.embarque), coalesce(a.pessoas, p.pessoas), coalesce(u.solo, p.jetski_solo, false)
  from public.jetski_usos u
  join public.jetskis j on j.id = u.jetski
  join public.pedidos p on p.id = u.pedido_id and p.status = 'aprovado'
  left join public.anotacoes a on a.bloqueio_id = p.bloqueio_id
  left join public.clientes c on c.user_id = p.cliente
  left join lateral (
    select x.nome, x.telefone from (
      select mm.nome, mm.telefone, 1 o from public.marinheiros mm where a.marinheiro is not null and mm.user_id = a.marinheiro and mm.lancha = p.lancha
      union all select f.nome, f.telefone, 2 from public.freelancers f where a.marinheiro is not null and f.user_id = a.marinheiro
      union all select mf.nome, mf.telefone, 3 from public.marinheiros mf where mf.lancha = p.lancha and mf.fixo) x order by x.o limit 1) m on true
  where u.removido_em is null and u.tipo = 'uso'
    and u.data >= (now() at time zone 'America/Sao_Paulo')::date
    and (j.dono = auth.uid() or public.e_admin())
  order by u.data, u.ini
$$;
revoke all on function public.jetski_passeio_contatos() from public, anon;
grant execute on function public.jetski_passeio_contatos() to authenticated, service_role;
