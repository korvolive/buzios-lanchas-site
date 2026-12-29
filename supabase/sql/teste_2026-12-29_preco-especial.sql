-- TESTE (não publicar): roda tudo e desfaz no fim com raise
-- Rodrigo 29/12/2026: "Período de preço especial" (precos.especiais) liberado para TODAS as lanchas, e o dono também cria.
-- Antes: só a Miss Bardot, só o administrador. Continua valendo acima de tudo na data (época, feriado, Réveillon, desconto)
-- e some sozinho quando a data passa.
--
-- precos.especiais (público, o site, o app e a VPS leem): [{nome, de, ate, g?, v4?, v7?}] = preço do CLIENTE, como sempre.
-- precos_especiais_neto (privado, só funções do banco): [{de, ate, n4?, n7?, b4?, b7?}] = valor do dono e parte da Búzios (v = n + b).
-- Miss Bardot: comissão zero, só o público (v = valor do dono).
-- Parte da Búzios (Rodrigo 29/12, card "mesma % da data"): a mesma % que a Búzios ganha em CADA dia (época, feriado ou Réveillon),
-- arredondada em R$ 10. Um período que atravessa épocas é gravado em faixas (mesmo g). O administrador pode fixar em R$.
-- O dono nunca vê nem escolhe a parte da Búzios.
-- Idempotente.

create table if not exists public.precos_especiais_neto (
  lancha text primary key references public.precos(lancha) on delete cascade,
  lista jsonb not null default '[]'::jsonb,
  atualizado_em timestamptz not null default now()
);
alter table public.precos_especiais_neto enable row level security;
revoke all on public.precos_especiais_neto from public, anon, authenticated;
grant select on public.precos_especiais_neto to authenticated;  -- só o administrador lê (contas do pedido no painel); o dono usa meus_especiais
drop policy if exists "precos_especiais_neto: admin lê" on public.precos_especiais_neto;
create policy "precos_especiais_neto: admin lê" on public.precos_especiais_neto for select using (public.e_admin());
-- períodos antigos de parceiras (feitos direto no precos.especiais): o preço do cliente fica igual, parte da Búzios 0
insert into public.precos_especiais_neto (lancha, lista)
select p.lancha, coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('de', e->>'de', 'ate', e->>'ate', 'n4', e->'v4', 'n7', e->'v7',
         'b4', case when e ? 'v4' then 0 end, 'b7', case when e ? 'v7' then 0 end))) from jsonb_array_elements(p.especiais) e), '[]'::jsonb)
  from public.precos p
 where p.lancha <> 'miss-bardot' and jsonb_typeof(p.especiais) = 'array' and jsonb_array_length(p.especiais) > 0
on conflict (lancha) do nothing;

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

-- 2) _valor_na_data: o período especial vem antes de tudo. Cliente = v4/v7 (público); dono = n4/n7 (privado, só parceiras;
--    sem n, segue a época como antes, igual à Miss Bardot)
create or replace function public._valor_na_data(l text, d date, h text, neto boolean)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare e jsonb; ev numeric; sx text := case when h = 'dia' then '7' when h = '3h' then '3' else '4' end;
begin
  if h <> 'noite' then
    if neto then
      select x.value into e from public.precos_especiais_neto p, jsonb_array_elements(p.lista) as x(value)
       where p.lancha = l and (x.value->>'de')::date <= d and d <= (x.value->>'ate')::date limit 1;
    else
      select x.value into e from public.precos p, jsonb_array_elements(coalesce(p.especiais, '[]'::jsonb)) as x(value)
       where p.lancha = l and (x.value->>'de')::date <= d and d <= (x.value->>'ate')::date limit 1;
    end if;
    if e is not null then
      ev := nullif(e->>((case when neto then 'n' else 'v' end) || sx), '')::numeric;
      if ev > 0 then return ev; end if;
    end if;
  end if;
  return public._valor_sem_especial(l, d, h, neto);
end $$;
revoke all on function public._valor_na_data(text, date, text, boolean) from public, anon, authenticated;

-- 3) parte da Búzios automática num dia: a mesma % que ela ganha nesse dia, arredondada em R$ 10 (sem tabela: 20%)
create or replace function public._esp_bz(l text, d date, h text, n int)
returns int language plpgsql stable security definer set search_path = public as $$
declare c numeric := public._valor_sem_especial(l, d, h, false); nn numeric := public._valor_sem_especial(l, d, h, true);
begin
  if n is null then return null; end if;
  return (case when nn > 0 and c > nn then round(n * (c - nn) / nn / 10) * 10 else round(n * 0.2 / 10) * 10 end)::int;
end $$;
revoke all on function public._esp_bz(text, date, text, int) from public, anon, authenticated;

-- 4) salvar a lista de períodos (administrador de qualquer lancha, ou o dono da lancha)
--    lista: [{nome, de, ate, g?, n4?, n7?, b4?, b7?}]  (n = valor do dono; na Miss Bardot é o próprio preço; b só do administrador)
--    base: ["de|ate", ...] dos períodos que a tela tinha; se o banco mudou nesse meio tempo, recusa (ESP_STALE) em vez de apagar o do outro
create or replace function public.salvar_especiais(l text, lista jsonb, base jsonb default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare adm boolean := public.e_admin(); mb boolean := (l = 'miss-bardot');
        hoje date := (now() at time zone 'America/Sao_Paulo')::date; ant jsonb; antn jsonb; it jsonb; x jsonb;
        pub jsonb := '[]'::jsonb; priv jsonb := '[]'::jsonb;
        de date; ate date; nm text; g text; n4 int; n7 int; eb4 int; eb7 int; b4 int; b7 int; rb4 int; rb7 int; rde date;
        dd date; c4 numeric; c7 numeric; novo boolean; au4 boolean; au7 boolean; dt date; f4 boolean; f7 boolean; rf4 boolean; rf7 boolean; aop text;
begin
  if not adm and not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'ESP_DONO'; end if;
  if jsonb_typeof(coalesce(lista, 'null'::jsonb)) <> 'array' or jsonb_array_length(lista) > 60 then raise exception 'ESP_BAD'; end if;
  select coalesce(especiais, '[]'::jsonb) into ant from precos where lancha = l for update;
  if not found then raise exception 'ESP_BAD'; end if;
  select q.lista into antn from precos_especiais_neto q where q.lancha = l; antn := coalesce(antn, '[]'::jsonb);
  if base is not null and (
       select coalesce(array_agg(k order by k), '{}') from (select distinct a.value->>'de' || '|' || (a.value->>'ate') k from jsonb_array_elements(ant) a where (a.value->>'ate')::date >= hoje) q)
     is distinct from (select coalesce(array_agg(k order by k), '{}') from (select distinct b.value #>> '{}' k from jsonb_array_elements(base) b) q) then
    raise exception 'ESP_STALE';
  end if;
  for it in select value from jsonb_array_elements(lista) loop
    begin
      de := (it->>'de')::date; ate := coalesce(nullif(it->>'ate', ''), it->>'de')::date;
      n4 := round(nullif(it->>'n4', '')::numeric); n7 := round(nullif(it->>'n7', '')::numeric);
      eb4 := case when adm then round(nullif(it->>'b4', '')::numeric) end; eb7 := case when adm then round(nullif(it->>'b7', '')::numeric) end;
      -- administrador mandou o campo da Búzios vazio = volta para o automático (a % de cada dia)
      au4 := adm and it ? 'b4' and eb4 is null; au7 := adm and it ? 'b7' and eb7 is null;
    exception when others then raise exception 'ESP_BAD'; end;
    nm := left(trim(coalesce(it->>'nome', '')), 40); g := nullif(left(coalesce(it->>'g', ''), 20), '');
    if de is null or ate is null or ate < de or ate < hoje or ate > hoje + 731 or nm = '' then raise exception 'ESP_BAD'; end if;
    if coalesce(n4, 0) < 0 or coalesce(n7, 0) < 0 or coalesce(n4, 0) > 99999 or coalesce(n7, 0) > 99999
       or coalesce(eb4, 0) < 0 or coalesce(eb7, 0) < 0 or coalesce(eb4, 0) > 99999 or coalesce(eb7, 0) > 99999 then raise exception 'ESP_BAD'; end if;
    if n4 <= 0 then n4 := null; end if; if n7 <= 0 then n7 := null; end if;
    if n4 is null and n7 is null then raise exception 'ESP_BAD'; end if;
    -- início no passado só se a faixa já existia (períodos já em andamento que a tela devolve sem mexer)
    if de < hoje and not exists (select 1 from jsonb_array_elements(ant) a where (a.value->>'de')::date = de) then raise exception 'ESP_BAD'; end if;
    -- novo ou mudado? (o que voltou igual não é conferido de novo: um período antigo não pode travar os outros)
    novo := not exists (select 1 from jsonb_array_elements(ant) a where (a.value->>'de')::date = de and (a.value->>'ate')::date = ate);
    if mb then
      pub := pub || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('nome', nm, 'de', de, 'ate', ate, 'g', g, 'v4', n4, 'v7', n7)));
      if not novo then novo := not exists (select 1 from jsonb_array_elements(ant) a where (a.value->>'de')::date = de and (a.value->>'ate')::date = ate
                                             and (a.value->>'v4')::int is not distinct from n4 and (a.value->>'v7')::int is not distinct from n7); end if;
    else
      -- parte da Búzios dia a dia: a que o administrador fixou; senão a que já estava nesse dia se o valor do dono não mudou; senão a % do dia.
      -- dias seguidos com a mesma parte viram uma faixa só.
      rde := null; dd := de;
      while dd <= ate + 1 loop
        if dd <= ate then
          select y.value into x from jsonb_array_elements(antn) y where (y.value->>'de')::date <= dd and dd <= (y.value->>'ate')::date limit 1;
          -- f4/f7: parte fixada pelo administrador (fica até ele voltar para o automático ou o valor do dono mudar)
          f4 := n4 is not null and (eb4 is not null or (not au4 and x is not null and (x->>'n4')::int = n4 and coalesce((x->>'bf4')::boolean, false)));
          f7 := n7 is not null and (eb7 is not null or (not au7 and x is not null and (x->>'n7')::int = n7 and coalesce((x->>'bf7')::boolean, false)));
          -- valor: o que o administrador mandou; vazio dele = automático; senão o que já estava no dia (mesmo valor do dono); senão a % do dia
          b4 := case when n4 is null then null when eb4 is not null then eb4 when au4 then public._esp_bz(l, dd, 'manha', n4)
                     when x is not null and (x->>'n4')::int = n4 and x ? 'b4' then (x->>'b4')::int else public._esp_bz(l, dd, 'manha', n4) end;
          b7 := case when n7 is null then null when eb7 is not null then eb7 when au7 then public._esp_bz(l, dd, 'dia', n7)
                     when x is not null and (x->>'n7')::int = n7 and x ? 'b7' then (x->>'b7')::int else public._esp_bz(l, dd, 'dia', n7) end;
        end if;
        if rde is not null and (dd > ate or b4 is distinct from rb4 or b7 is distinct from rb7 or f4 is distinct from rf4 or f7 is distinct from rf7) then
          if g is null and (dd <= ate or rde > de) then g := substr(md5(random()::text || clock_timestamp()::text), 1, 8); end if;
          pub := pub || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('nome', nm, 'de', rde, 'ate', dd - 1, 'g', g, 'v4', n4 + rb4, 'v7', n7 + rb7)));
          priv := priv || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('de', rde, 'ate', dd - 1, 'n4', n4, 'n7', n7, 'b4', rb4, 'b7', rb7,
                                                                        'bf4', case when rf4 then true end, 'bf7', case when rf7 then true end)));
          if not novo then novo := not exists (select 1 from jsonb_array_elements(antn) y where (y.value->>'de')::date = rde and (y.value->>'ate')::date = dd - 1
                                                 and (y.value->>'n4')::int is not distinct from n4 and (y.value->>'n7')::int is not distinct from n7
                                                 and (y.value->>'b4')::int is not distinct from rb4 and (y.value->>'b7')::int is not distinct from rb7); end if;
          rde := null;
        end if;
        if dd <= ate and rde is null then rde := dd; rb4 := b4; rb7 := b7; rf4 := f4; rf7 := f7; end if;
        dd := dd + 1;
      end loop;
    end if;
    -- o passeio de 7 horas nunca fica mais barato (nem igual) que o de 4 horas, para o cliente (só no que é novo ou mudou)
    if novo and not mb then
      for dt in select generate_series(de, ate, interval '1 day')::date loop
        -- dono: valor entre metade e o triplo do valor normal dele no dia (evita erro de digitação; o administrador não tem limite)
        if not adm then
          c7 := public._valor_sem_especial(l, dt, 'manha', true);
          if n4 is not null and c7 > 0 and (n4 < round(c7 / 2 / 50) * 50 or n4 > c7 * 3) then
            raise exception 'ESP_FAIXA|%|%|%', to_char(dt, 'DD/MM/YYYY'), round(c7 / 2 / 50) * 50, c7 * 3; end if;
          c7 := public._valor_sem_especial(l, dt, 'dia', true);
          if n7 is not null and c7 > 0 and (n7 < round(c7 / 2 / 50) * 50 or n7 > c7 * 3) then
            raise exception 'ESP_FAIXA|%|%|%', to_char(dt, 'DD/MM/YYYY'), round(c7 / 2 / 50) * 50, c7 * 3; end if;
        end if;
        -- pedido ainda sem pagamento nesse dia: o repasse do dono sairia do valor novo e o cliente já viu o antigo
        if exists (select 1 from pedidos q where q.lancha = l and q.data = dt and q.status in ('pendente', 'aprovado')
                    and q.bloqueio_id is null and q.repasse_dono is null) then
          raise exception 'ESP_PEDIDO|%', to_char(dt, 'DD/MM/YYYY'); end if;
      end loop;
    end if;
    if novo then
      for x in select value from jsonb_array_elements(pub) where (value->>'de')::date >= de and (value->>'ate')::date <= ate loop
        dd := (x->>'de')::date;
        while dd <= (x->>'ate')::date loop
          c4 := coalesce(nullif(x->>'v4', '')::numeric, public._valor_sem_especial(l, dd, 'manha', false));
          c7 := coalesce(nullif(x->>'v7', '')::numeric, public._valor_sem_especial(l, dd, 'dia', false));
          if c4 > 0 and c7 > 0 and c7 <= c4 then raise exception 'ESP_7H|%|%', to_char(dd, 'DD/MM/YYYY'), case when x ? 'v4' then c7 else c4 end; end if;
          dd := dd + 1;
        end loop;
      end loop;
    end if;
  end loop;
  -- faixas não podem se encostar
  if exists (select 1 from (select value, row_number() over () i from jsonb_array_elements(pub)) a,
                           (select value, row_number() over () i from jsonb_array_elements(pub)) b
              where a.i < b.i and (a.value->>'de')::date <= (b.value->>'ate')::date and (b.value->>'de')::date <= (a.value->>'ate')::date) then
    raise exception 'ESP_OVER';
  end if;
  -- passeios da Búzios já marcados nos dias de período especial (antes ou depois): guarda o líquido do dono de hoje,
  -- para o período novo não mudar o que o dono vê nem o relatório de lucro de passeio já vendido
  if not mb then
    -- a trava trava_valor_buzios devolve o neto_dono antigo quando quem salva é o dono; esta gravação é do sistema
    aop := current_setting('app.auto_op', true);
    perform set_config('app.auto_op', '1', true);
    update anotacoes a set neto_dono = coalesce(public._neto_hora_extra(b.lancha, b.data, b.horario, a.hora_ini, a.hora_fim, a.valor),
                                                public.preco_neto_tabela(b.lancha, b.data, b.horario))
      from bloqueios b
     where a.bloqueio_id = b.id and b.lancha = l and b.data >= hoje and a.origem = 'buzios' and a.neto_dono is null
       and exists (select 1 from jsonb_array_elements(antn || priv) y where (y.value->>'de')::date <= b.data and b.data <= (y.value->>'ate')::date);
    perform set_config('app.auto_op', coalesce(aop, ''), true);
  end if;
  update precos set especiais = pub, atualizado_em = now() where lancha = l;
  insert into precos_especiais_neto (lancha, lista, atualizado_em) values (l, priv, now())
    on conflict (lancha) do update set lista = excluded.lista, atualizado_em = excluded.atualizado_em;
  -- quem salvou recebe de volta a lista como a tela dele mostra (o dono, só o valor dele)
  return jsonb_build_object('ok', true, 'especiais', public.meus_especiais(l));
end $$;
drop function if exists public.salvar_especiais(text, jsonb);
revoke all on function public.salvar_especiais(text, jsonb, jsonb) from public, anon;
grant execute on function public.salvar_especiais(text, jsonb, jsonb) to authenticated, service_role;

-- 5) a lista para a tela: o administrador vê valor do dono, parte da Búzios e cliente; o dono vê só o valor dele
create or replace function public.meus_especiais(l text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date; adm boolean := public.e_admin(); mb boolean := (l = 'miss-bardot');
begin
  if not adm and not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'ESP_DONO'; end if;
  return coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('nome', e->>'nome', 'de', e->>'de', 'ate', e->>'ate', 'g', e->>'g',
            'n4', case when mb then e->'v4' else nv->'n4' end, 'n7', case when mb then e->'v7' else nv->'n7' end)
            || case when adm and not mb then jsonb_strip_nulls(jsonb_build_object('b4', nv->'b4', 'b7', nv->'b7', 'bf4', nv->'bf4', 'bf7', nv->'bf7', 'v4', e->'v4', 'v7', e->'v7')) else '{}'::jsonb end)
            order by e->>'de')
     from precos p cross join jsonb_array_elements(coalesce(p.especiais, '[]'::jsonb)) e
     left join lateral (select y.value nv from precos_especiais_neto q, jsonb_array_elements(q.lista) y
                         where q.lancha = l and y.value->>'de' = e->>'de' and y.value->>'ate' = e->>'ate' limit 1) z on true
     where p.lancha = l and (e->>'ate')::date >= hoje), '[]'::jsonb);
end $$;
revoke all on function public.meus_especiais(text) from public, anon;
grant execute on function public.meus_especiais(text) to authenticated, service_role;
do $t$
declare r jsonb; msg text := ''; own text := '{"sub":"009450e6-c59f-451e-bed5-be66614081f5","role":"authenticated"}';
begin
  perform set_config('request.jwt.claims', own, true);
  msg := msg || format('0 an123=%s pnt30=%s; ', (select neto_dono from anotacoes where bloqueio_id=123), public.preco_neto_tabela('bubbles','2026-12-30','dia'));
  begin perform public.salvar_especiais('bubbles', '[{"nome":"x","de":"2026-12-31","ate":"2026-12-31","n4":7000,"n7":9000}]'::jsonb, '[]'::jsonb); exception when others then msg := msg || 'A faixa=' || sqlerrm || '; '; end;
  begin perform public.salvar_especiais('bubbles', '[{"nome":"x","de":"2026-12-31","ate":"2026-12-31","n4":1000}]'::jsonb, '[]'::jsonb); exception when others then msg := msg || 'A2 faixa=' || sqlerrm || '; '; end;
  r := public.salvar_especiais('bubbles', '[{"nome":"R31","de":"2026-12-31","ate":"2026-12-31","n4":3000},{"nome":"R30","de":"2026-12-30","ate":"2026-12-30","n7":5000}]'::jsonb, '[]'::jsonb);
  msg := msg || format('B an123=%s an367=%s pnt30=%s pt30=%s pt31=%s pnt31=%s autoop=[%s]; ', (select neto_dono from anotacoes where bloqueio_id=123), (select neto_dono from anotacoes where bloqueio_id=367), public.preco_neto_tabela('bubbles','2026-12-30','dia'), public.preco_tabela('bubbles','2026-12-30','dia'), public.preco_tabela('bubbles','2026-12-31','manha'), public.preco_neto_tabela('bubbles','2026-12-31','manha'), current_setting('app.auto_op', true));
  begin perform public.salvar_especiais('midas', '[]'::jsonb, '[]'::jsonb); exception when others then msg := msg || 'C dono=' || sqlerrm || '; '; end;
  raise exception 'TESTE %', msg;
end $t$;
