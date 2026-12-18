-- publicar: auto
-- Rodrigo 18/12: o mercado pode tirar um item do ar (chave em cada item do catálogo, todos ligados por padrão).
-- Coluna separada de "ativo" (ativo = catálogo da Búzios; pausado = escolha do mercado), então a sincronização do catálogo não mexe nela.
-- Item pausado some do site e não entra em pedido novo; pedido já feito com ele continua valendo. Idempotente.
alter table public.mercado_produtos add column if not exists pausado boolean not null default false;

create or replace function public.mercado_produto_pausar(p_id bigint, p_pausado boolean)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare i public.mercado_produtos;
begin
  select * into i from public.mercado_produtos where id = p_id;
  if i.id is null or not public.pode_mercado(i.mercado) then raise exception 'SEM_PERMISSAO'; end if;
  if not i.ativo then raise exception 'SO_ADMIN'; end if;
  update public.mercado_produtos set pausado = coalesce(p_pausado, false) where id = p_id;
  return coalesce(p_pausado, false);
end $$;
revoke all on function public.mercado_produto_pausar(bigint, boolean) from public, anon;
grant execute on function public.mercado_produto_pausar(bigint, boolean) to authenticated, service_role;

drop function if exists public.mercado_produtos_meus(uuid);
create function public.mercado_produtos_meus(p_mercado uuid default null)
returns table (id bigint, categoria text, nome text, detalhe text, neto numeric, pacote integer, valor numeric, ativo boolean, ordem integer, foto text,
               preco_min numeric, preco_max numeric, pausado boolean)
language sql stable security definer set search_path to 'public' as $$
  select i.id, i.categoria, i.nome, i.detalhe, i.neto, i.pacote, case when public.e_admin() then public.mercado_preco(i.neto, m.comissao_pct) end, i.ativo, i.ordem,
         i.foto, (public.mercado_faixa(i.ref))[1], (public.mercado_faixa(i.ref))[2], i.pausado
    from public.mercado_produtos i join public.mercados m on m.id = i.mercado
   where i.mercado = coalesce(p_mercado, public._mercado_meu()) and public.pode_mercado(i.mercado)
   order by i.ativo desc, i.ordem, i.nome
$$;
revoke all on function public.mercado_produtos_meus(uuid) from public, anon;
grant execute on function public.mercado_produtos_meus(uuid) to authenticated, service_role;

create or replace function public.mercados_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', m.id, 'nome', m.nome, 'foto', m.foto, 'bio', m.bio, 'instagram', m.instagram,
      'minimo', m.minimo, 'antecedencia_h', m.antecedencia_h,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'categoria', i.categoria, 'nome', i.nome, 'detalhe', i.detalhe,
                                                             'pacote', i.pacote, 'valor', public.mercado_preco(i.neto, m.comissao_pct),
                                                             'foto', i.foto, 'grupo', public.mercado_grupo(i.categoria))
                                 order by i.ordem, i.nome)
                           from public.mercado_produtos i where i.mercado = m.id and i.ativo and not i.pausado), '[]'::jsonb))
    order by m.nome), '[]'::jsonb)
  from public.mercados m
  where m.ativo and not m.oculto and m.foto is not null
    and exists (select 1 from public.mercado_produtos i where i.mercado = m.id and i.ativo and not i.pausado)
    and (p_data is null or not exists (select 1 from public.mercado_fechados f where f.mercado = m.id and f.data = p_data))
$$;

-- pedido novo ou com itens alterados não aceita item pausado (o mesmo trigger de antes, só com "and not pausado")
create or replace function public.tg_pedido_mercado()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare m public.mercados; tela boolean := auth.uid() is not null and not public.e_admin(); adm boolean := public.e_admin();
  it jsonb; pr public.mercado_produtos; q int; vi numeric := 0; ni numeric := 0; itens jsonb := '[]'::jsonb; vistos bigint[] := '{}'; un numeric;
  tot jsonb := '{}'::jsonb; g text;
begin
  if tg_op = 'UPDATE' then
    if tela and (new.mercado, new.mercado_itens, new.mercado_valor, new.mercado_neto, new.mercado_pct, new.mercado_repasse, new.mercado_repasse_em,
                 new.mercado_entregue_em, new.mercado_entregue_por)
        is distinct from (old.mercado, old.mercado_itens, old.mercado_valor, old.mercado_neto, old.mercado_pct, old.mercado_repasse, old.mercado_repasse_em,
                 old.mercado_entregue_em, old.mercado_entregue_por)
        and coalesce(current_setting('app.mercado_ok', true), '') <> '1' then
      new.mercado := old.mercado; new.mercado_itens := old.mercado_itens; new.mercado_valor := old.mercado_valor; new.mercado_neto := old.mercado_neto;
      new.mercado_pct := old.mercado_pct; new.mercado_repasse := old.mercado_repasse; new.mercado_repasse_em := old.mercado_repasse_em;
      new.mercado_entregue_em := old.mercado_entregue_em; new.mercado_entregue_por := old.mercado_entregue_por;
    end if;
    if (new.mercado, new.mercado_itens) is not distinct from (old.mercado, old.mercado_itens) then return new; end if; -- valor combinado fica
    if old.mercado_repasse is not null or old.mercado_entregue_em is not null then raise exception 'MERCADO_ENTREGUE'; end if;
  else
    new.mercado_repasse := null; new.mercado_repasse_em := null; new.mercado_entregue_em := null; new.mercado_entregue_por := null;
  end if;
  if new.mercado is null then
    new.mercado_itens := null; new.mercado_valor := null; new.mercado_neto := null; new.mercado_pct := null; return new;
  end if;
  select * into m from public.mercados where id = new.mercado;
  if m.id is null or not m.ativo or (m.oculto and not adm and auth.uid() is not null) then raise exception 'MERCADO_INDISPONIVEL'; end if;
  if m.user_id = new.cliente then raise exception 'MERCADO_INDISPONIVEL'; end if;
  if not adm then
    if public.mercado_tarde(m.id, new.data, new.horario, new.hora_ini::text) then raise exception 'MERCADO_TARDE'; end if;
    if exists (select 1 from public.mercado_fechados f where f.mercado = m.id and f.data = new.data) then raise exception 'MERCADO_FECHADO'; end if;
  end if;
  if new.mercado_itens is null or jsonb_typeof(new.mercado_itens) <> 'array' then raise exception 'MERCADO_ITENS'; end if;
  if jsonb_array_length(new.mercado_itens) < 1 or jsonb_array_length(new.mercado_itens) > 60 then raise exception 'MERCADO_ITENS'; end if;
  for it in select x from jsonb_array_elements(new.mercado_itens) x loop
    if jsonb_typeof(it) <> 'object' or coalesce(it->>'id', '') !~ '^\d{1,12}$' or coalesce(it->>'qtd', '') !~ '^\d{1,3}$' then raise exception 'MERCADO_ITENS'; end if;
    q := (it->>'qtd')::int;
    if q < 1 or q > 480 or ((it->>'id')::bigint = any(vistos)) then raise exception 'MERCADO_ITENS'; end if;
    select * into pr from public.mercado_produtos where id = (it->>'id')::bigint and mercado = m.id and ativo and not pausado;
    if pr.id is null then raise exception 'MERCADO_ITENS'; end if;
    if q % pr.pacote <> 0 then raise exception 'MERCADO_PACOTE'; end if;
    vistos := vistos || pr.id;
    g := public.mercado_grupo(pr.categoria);
    tot := jsonb_set(tot, array[g], to_jsonb(coalesce((tot->>g)::int, 0) + q));
    un := public.mercado_preco(pr.neto, m.comissao_pct);
    itens := itens || jsonb_build_array(jsonb_build_object('id', pr.id, 'categoria', pr.categoria, 'nome', pr.nome, 'detalhe', pr.detalhe, 'qtd', q,
                                                           'pacote', pr.pacote, 'neto', pr.neto, 'valor', un));
    ni := ni + q * pr.neto; vi := vi + q * un;
  end loop;
  if not adm then
    for g in select jsonb_object_keys(tot) loop
      if (tot->>g)::int > public.mercado_limite(g, new.pessoas) then raise exception 'MERCADO_LIMITE'; end if;
    end loop;
    if vi < m.minimo then raise exception 'MERCADO_MINIMO'; end if;
  end if;
  if vi > 20000 then raise exception 'MERCADO_ITENS'; end if;
  new.mercado_itens := itens; new.mercado_pct := m.comissao_pct;
  new.mercado_neto := round(ni, 2); new.mercado_valor := round(vi, 2);
  return new;
end $function$;
revoke all on function public.tg_pedido_mercado() from public, anon, authenticated;
