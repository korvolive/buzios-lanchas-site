-- publicar: auto
-- 2026-12-17: embarque comum do grupo (pedido do Rodrigo 14/12). Achado pelo teste diário: grupo Miss Bardot + Midas de MANHÃ
-- era lançado no Píer do Golfinho, mas o gatilho a0_embarque_periodo trocava a Miss Bardot para Porto Veleiro (padrão da manhã dela)
-- na consulta e de novo no passeio. Correção: (1) o gatilho não mexe em consulta/passeio de grupo que já tem embarque;
-- (2) lancar_grupo_operador grava o embarque comum em todas as consultas do grupo. Fora de grupo nada muda.
-- create or replace com a mesma assinatura: as permissões continuam. Idempotente.

create or replace function public.tg_embarque_periodo()
 returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare lch text; hr text;
begin
  -- grupo: o embarque comum já foi escolhido pelo lancar_grupo_operador (todas as lanchas no mesmo local)
  if tg_table_name in ('anotacoes', 'consultas') and new.grupo is not null and nullif(btrim(coalesce(new.embarque, '')), '') is not null then return new; end if;
  if tg_table_name = 'anotacoes' then
    -- edição de passeio que já existe (upsert do painel): o local escolhido fica
    if exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then return new; end if;
    select b.lancha, b.horario into lch, hr from public.bloqueios b where b.id = new.bloqueio_id;
  else
    if tg_table_name = 'pedidos' then
      if new.bloqueio_id is not null then return new; end if;
    end if;
    lch := new.lancha; hr := new.horario;
  end if;
  if lch is null then return new; end if;
  if hr in ('manha', 'tarde') then
    new.embarque := coalesce(public._embarque_periodo(lch, hr, new.embarque), new.embarque);
  end if;
  if nullif(btrim(coalesce(new.embarque, '')), '') is null then
    new.embarque := public._embarque_padrao(lch, hr);
  end if;
  return new;
end $function$;

create or replace function public.lancar_grupo_operador(p_itens jsonb, p_data date, p_horario text, p_nome text, p_tel text, p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_sinal numeric DEFAULT NULL::numeric, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare g uuid := gen_random_uuid(); n int; it jsonb; i int := 0; ids bigint[] := '{}'; vs numeric[] := '{}'; tot numeric := 0; usado numeric := 0;
        s numeric; cid bigint; pes int := 0; v numeric; mins numeric := 0; sobra numeric;
        golfinho constant text := 'Píer do Golfinho (Praia dos Ossos)'; comum text[] := null; locs text[]; emb text;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  n := coalesce(jsonb_array_length(p_itens), 0);
  if n < 2 or n > 5 then raise exception 'O grupo precisa de 2 a 5 lanchas'; end if;
  if (select count(distinct x->>'lancha') from jsonb_array_elements(p_itens) x) <> n then raise exception 'Cada lancha só uma vez no grupo'; end if;
  -- embarque em comum: locais de cada lancha no período (manha/tarde/dia, senão 4h ou 7h)
  for it in select * from jsonb_array_elements(p_itens) loop
    select array(select jsonb_array_elements_text(coalesce(l.dados->'embarque'->p_horario, l.dados->'embarque'->(case when p_horario = 'dia' then '7' else '4' end))))
      into locs from public.lanchas l where l.slug = it->>'lancha';
    if it->>'lancha' = 'miss-bardot' then locs := coalesce(locs, '{}') || golfinho; end if;
    if coalesce(cardinality(locs), 0) > 0 then
      comum := case when comum is null then locs else array(select unnest(comum) intersect select unnest(locs)) end;
    end if;
  end loop;
  emb := nullif(trim(coalesce(p_embarque, '')), '');
  if comum is not null then
    if cardinality(comum) = 0 then raise exception 'As lanchas deste grupo não têm um local de embarque em comum'; end if;
    if emb is null or not (emb = any(comum)) then
      emb := case when golfinho = any(comum) then golfinho else comum[1] end;
    end if;
  end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    v := coalesce(nullif(it->>'valor','')::numeric, public.preco_tabela(it->>'lancha', p_data, p_horario), 0);
    vs := vs || v; tot := tot + v; mins := mins + ceil(v * 0.1); pes := pes + coalesce((it->>'pessoas')::int, 0);
  end loop;
  if p_sinal is not null and p_sinal > 0 and tot > 0 and p_sinal < mins then
    raise exception 'Sinal do grupo: zero (pré-reserva) ou no mínimo R$ % (10%% de cada lancha)', to_char(mins, 'FM999G999');
  end if;
  sobra := coalesce(p_sinal, 0) - mins;
  for it in select * from jsonb_array_elements(p_itens) loop
    i := i + 1;
    s := case when p_sinal is null then null when p_sinal = 0 then 0
              when i = n then p_sinal - usado
              else ceil(vs[i] * 0.1) + floor(sobra * vs[i] / nullif(tot, 0)) end;
    usado := usado + coalesce(s, 0);
    cid := public.lancar_pedido_operador(it->>'lancha', p_data, p_horario, (it->>'pessoas')::int, p_nome, p_tel, p_email, p_lang, emb,
                                         nullif(it->>'valor','')::numeric, s, p_hora_ini, p_hora_fim, p_obs);
    ids := ids || cid;
  end loop;
  update public.consultas set grupo = g, embarque = coalesce(emb, embarque),
         obs = concat_ws(' · ', '👥 Grupo de ' || pes || ' pessoas em ' || n || ' lanchas', nullif(obs, ''))
   where id = any(ids);
  return jsonb_build_object('grupo', g, 'ids', to_jsonb(ids), 'embarque', emb);
end $function$;
