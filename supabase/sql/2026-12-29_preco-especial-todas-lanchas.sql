-- publicar: auto
-- Rodrigo 29/12/2026: "Período de preço especial" (precos.especiais) liberado para TODAS as lanchas, e o dono também cria.
-- Antes: só a Miss Bardot, só o administrador. Continua valendo acima de tudo na data (época, feriado, Réveillon, desconto)
-- e some sozinho quando a data passa.
--
-- Cada faixa em precos.especiais:
--   v4/v7 = preço do cliente (como sempre; site, app, vendedores e VPS já leem isso)
--   n4/n7 = valor do dono (o neto) nas parceiras; b4/b7 = parte da Búzios em R$ (v = n + b)
--   Miss Bardot: só v4/v7 (comissão zero, como antes).
-- A parte da Búzios, quando o administrador não escolhe, segue a mesma % que a Búzios ganha naquela data (igual à virada),
-- arredondada em R$ 10. O dono nunca escolhe nem vê a parte da Búzios.
-- Idempotente.

-- 1) valor sem o período especial (o corpo antigo de _valor_na_data, sem o bloco do especial)
create or replace function public._valor_sem_especial(l text, d date, h text, neto boolean)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare r public.precos%rowtype; h7 boolean := (h = 'dia');
        suf text := case when h = 'dia' then '7' when h = '3h' then '3' else '' end;
        base text; k text; col text; v numeric; pc numeric := 0; rx numeric := 0; w int; ds jsonb; tenta text;
        vn record;
begin
  if h = 'noite' then
    -- virada (31/12, 22h às 5h): valor próprio da lancha (Rodrigo 20/12/2026)
    if not neto and exists (select 1 from public.precos p where p.lancha = l and p.virada_on = false) then return null; end if;
    select n.neto, n.comissao into vn from public.precos_neto n where n.lancha = l and n.chave = 'virada' and n.neto > 0;
    if vn.neto > 0 then
      if neto then return vn.neto; end if;
      return vn.neto + coalesce(vn.comissao, 0) + coalesce((select p.bz_virada from public.precos p where p.lancha = l), 0);
    end if;
    v := public._valor_na_data(l, d, 'dia', neto);
    return case when v > 0 then v + 1000 end;
  end if;
  select * into r from public.precos where lancha = l;
  if r.lancha is null then return null; end if;
  base := public._epoca(d);
  k := case when base <> 'reveillon' and public._feriadao(d, r.sem_feriados) is not null then 'pico' else base end;
  col := (case when k = 'reveillon' then 'alta' when k = 'pico' then base else k end);
  foreach tenta in array (case col when 'alta' then array['alta','media','baixa'] when 'media' then array['media','baixa'] else array[col] end) loop
    if neto then
      select n.neto into v from public.precos_neto n where n.lancha = l and n.chave = tenta || suf;
    else
      v := (to_jsonb(r)->>(tenta || suf))::numeric;
    end if;
    exit when v > 0;
  end loop;
  if not (v > 0) then return null; end if;
  if k = 'reveillon' then
    if extract(month from d)::int in (2, 3) then
      pc := coalesce(case when h7 then coalesce(r.pct_carnaval7, r.pct_carnaval) else r.pct_carnaval end,
                     case when h7 then coalesce(r.pct_reveillon7, r.pct_reveillon) else r.pct_reveillon end, 0);
      if not neto then rx := coalesce(case when h7 then r.bz_carnaval7 else r.bz_carnaval end, 0); end if;
    else
      pc := coalesce(case when h7 then coalesce(r.pct_reveillon7, r.pct_reveillon) else r.pct_reveillon end, 0);
      if not neto then rx := coalesce(case when h7 then r.bz_reveillon7 else r.bz_reveillon end, 0); end if;
    end if;
  elsif k = 'pico' then
    pc := coalesce(r.pct_feriado, 0);
  else
    w := extract(dow from d)::int; ds := coalesce(r.desc_semana, '{}'::jsonb);
    if w between 1 and 4 and k in ('baixa','media','alta') then
      pc := - coalesce(nullif(ds->>(k || suf), '')::numeric, nullif(ds->>k, '')::numeric, 0);
    end if;
  end if;
  return (case when pc <> 0 then (floor(v::float8 * (1 + pc::float8/100) / 10 + 0.5) * 10)::numeric else v end) + rx;
end $$;
revoke all on function public._valor_sem_especial(text, date, text, boolean) from public, anon, authenticated;

-- 2) _valor_na_data: o período especial vem antes de tudo. Cliente = v4/v7; dono = n4/n7 (só parceiras; sem n, segue a época como antes)
create or replace function public._valor_na_data(l text, d date, h text, neto boolean)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare e jsonb; ev numeric; sx text := case when h = 'dia' then '7' when h = '3h' then '3' else '4' end;
begin
  if h <> 'noite' then
    select x.value into e from public.precos p, jsonb_array_elements(coalesce(p.especiais, '[]'::jsonb)) as x(value)
     where p.lancha = l and (x.value->>'de')::date <= d and d <= (x.value->>'ate')::date limit 1;
    if e is not null then
      ev := nullif(e->>((case when neto then 'n' else 'v' end) || sx), '')::numeric;
      if ev > 0 then return ev; end if;
    end if;
  end if;
  return public._valor_sem_especial(l, d, h, neto);
end $$;
revoke all on function public._valor_na_data(text, date, text, boolean) from public, anon, authenticated;

-- 3) salvar a lista de períodos (administrador de qualquer lancha, ou o dono da lancha)
--    lista: [{nome, de, ate, g?, n4?, n7?, b4?, b7?}]  (n = valor do dono; na Miss Bardot é o próprio preço)
create or replace function public.salvar_especiais(l text, lista jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare adm boolean := public.e_admin(); mb boolean := (l = 'miss-bardot');
        hoje date := (now() at time zone 'America/Sao_Paulo')::date; ant jsonb; it jsonb; o jsonb; res jsonb := '[]'::jsonb;
        de date; ate date; nm text; n4 int; n7 int; b4 int; b7 int; dd date; c4 numeric; c7 numeric; x jsonb;
begin
  if not adm and not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'ESP_DONO'; end if;
  if jsonb_typeof(coalesce(lista, 'null'::jsonb)) <> 'array' or jsonb_array_length(lista) > 60 then raise exception 'ESP_BAD'; end if;
  select coalesce(especiais, '[]'::jsonb) into ant from precos where lancha = l;
  if not found then raise exception 'ESP_BAD'; end if;
  for it in select value from jsonb_array_elements(lista) loop
    begin
      de := (it->>'de')::date; ate := coalesce(nullif(it->>'ate', ''), it->>'de')::date;
    exception when others then raise exception 'ESP_BAD'; end;
    nm := left(trim(coalesce(it->>'nome', '')), 40);
    n4 := round(nullif(it->>'n4', '')::numeric); n7 := round(nullif(it->>'n7', '')::numeric);
    if de is null or ate is null or ate < de or ate < hoje or ate > hoje + 731 or nm = '' then raise exception 'ESP_BAD'; end if;
    if coalesce(n4, 0) < 0 or coalesce(n7, 0) < 0 or coalesce(n4, 0) > 99999 or coalesce(n7, 0) > 99999 then raise exception 'ESP_BAD'; end if;
    if not (coalesce(n4, 0) > 0 or coalesce(n7, 0) > 0) then raise exception 'ESP_BAD'; end if;
    -- início no passado só se a faixa já existia (editar um período em andamento)
    if de < hoje and not exists (select 1 from jsonb_array_elements(ant) a where (a.value->>'de')::date = de) then raise exception 'ESP_BAD'; end if;
    if n4 <= 0 then n4 := null; end if; if n7 <= 0 then n7 := null; end if;
    if mb then
      o := jsonb_build_object('nome', nm, 'de', de, 'ate', ate, 'v4', n4, 'v7', n7);
    else
      -- parte da Búzios: o administrador pode escolher (b4/b7 em R$); senão mantém a da mesma faixa se o valor do dono não mudou; senão a % da data
      b4 := null; b7 := null;
      if adm and nullif(it->>'b4', '') is not null then b4 := greatest(0, least(99999, round((it->>'b4')::numeric))); end if;
      if adm and nullif(it->>'b7', '') is not null then b7 := greatest(0, least(99999, round((it->>'b7')::numeric))); end if;
      select a.value into x from jsonb_array_elements(ant) a where (a.value->>'de')::date = de limit 1;
      if b4 is null and n4 is not null and x is not null and (x->>'n4')::int = n4 and x ? 'b4' then b4 := (x->>'b4')::int; end if;
      if b7 is null and n7 is not null and x is not null and (x->>'n7')::int = n7 and x ? 'b7' then b7 := (x->>'b7')::int; end if;
      if b4 is null and n4 is not null then
        -- c4 = preço do cliente na data, c7 = valor do dono na data (sem o especial)
        c4 := public._valor_sem_especial(l, de, 'manha', false); c7 := public._valor_sem_especial(l, de, 'manha', true);
        b4 := case when c7 > 0 and c4 > c7 then round(n4 * (c4 - c7) / c7 / 10) * 10 else round(n4 * 0.2 / 10) * 10 end;
      end if;
      if b7 is null and n7 is not null then
        c4 := public._valor_sem_especial(l, de, 'dia', false); c7 := public._valor_sem_especial(l, de, 'dia', true);
        b7 := case when c7 > 0 and c4 > c7 then round(n7 * (c4 - c7) / c7 / 10) * 10 else round(n7 * 0.2 / 10) * 10 end;
      end if;
      o := jsonb_build_object('nome', nm, 'de', de, 'ate', ate, 'n4', n4, 'n7', n7, 'b4', case when n4 is not null then b4 end, 'b7', case when n7 is not null then b7 end,
                              'v4', case when n4 is not null then n4 + b4 end, 'v7', case when n7 is not null then n7 + b7 end);
    end if;
    if nullif(it->>'g', '') is not null then o := o || jsonb_build_object('g', left(it->>'g', 20)); end if;
    res := res || jsonb_build_array(jsonb_strip_nulls(o));
  end loop;
  -- faixas não podem se encostar
  if exists (select 1 from (select value, row_number() over () i from jsonb_array_elements(res)) a,
                           (select value, row_number() over () i from jsonb_array_elements(res)) b
              where a.i < b.i and (a.value->>'de')::date <= (b.value->>'ate')::date and (b.value->>'de')::date <= (a.value->>'ate')::date) then
    raise exception 'ESP_OVER';
  end if;
  -- o passeio de 7 horas nunca fica mais barato (nem igual) que o de 4 horas, para o cliente, em nenhum dia
  for x in select value from jsonb_array_elements(res) loop
    dd := (x->>'de')::date;
    while dd <= (x->>'ate')::date loop
      c4 := coalesce(nullif(x->>'v4', '')::numeric, public._valor_sem_especial(l, dd, 'manha', false));
      c7 := coalesce(nullif(x->>'v7', '')::numeric, public._valor_sem_especial(l, dd, 'dia', false));
      if c4 > 0 and c7 > 0 and c7 <= c4 then raise exception 'ESP_7H|%|%', to_char(dd, 'DD/MM/YYYY'), case when x ? 'v4' then c7 else c4 end; end if;
      dd := dd + 1;
    end loop;
  end loop;
  update precos set especiais = res, atualizado_em = now() where lancha = l;
  -- o dono recebe de volta só o valor dele (sem a parte da Búzios)
  return jsonb_build_object('ok', true, 'especiais', case when adm then res else public.meus_especiais(l) end);
end $$;
revoke all on function public.salvar_especiais(text, jsonb) from public, anon;
grant execute on function public.salvar_especiais(text, jsonb) to authenticated, service_role;

-- 4) o dono vê os períodos da lancha dele só com o valor dele (sem a parte da Búzios)
create or replace function public.meus_especiais(l text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not public.e_admin() and not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'ESP_DONO'; end if;
  return coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('nome', e->>'nome', 'de', e->>'de', 'ate', e->>'ate', 'g', e->>'g',
            'n4', coalesce(e->'n4', case when l = 'miss-bardot' then e->'v4' end), 'n7', coalesce(e->'n7', case when l = 'miss-bardot' then e->'v7' end)))
            order by e->>'de')
     from precos p, jsonb_array_elements(coalesce(p.especiais, '[]'::jsonb)) e
     where p.lancha = l and (e->>'ate')::date >= hoje), '[]'::jsonb);
end $$;
revoke all on function public.meus_especiais(text) from public, anon;
grant execute on function public.meus_especiais(text) to authenticated, service_role;
