-- publicar: auto
-- Grupo de lanchas: um embarque só, que TODAS as lanchas do grupo aceitam (Rodrigo 2026-12-14).
-- O sistema escolhe sozinho (Píer do Golfinho de preferência). No grupo, a Miss Bardot também pode
-- embarcar no Píer do Golfinho em qualquer período (sozinha ela segue a regra dela). Sem local em comum: recusa.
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
  update public.consultas set grupo = g,
         obs = concat_ws(' · ', '👥 Grupo de ' || pes || ' pessoas em ' || n || ' lanchas', nullif(obs, ''))
   where id = any(ids);
  return jsonb_build_object('grupo', g, 'ids', to_jsonb(ids), 'embarque', emb);
end $function$;
