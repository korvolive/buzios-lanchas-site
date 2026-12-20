-- publicar: auto
-- Preço da VIRADA (Réveillon noturno, 31/12, 22h às 5h). Rodrigo 20/12/2026.
-- Antes: em todas as lanchas a noite valia o de 7 horas do Réveillon + R$ 1.000 (fixo no código).
-- Agora cada lancha tem o seu valor da virada:
--   * neto do dono = precos_neto chave 'virada' (o dono escolhe no app; o administrador também edita);
--   * comissão da Búzios = precos_neto.comissao da mesma linha (taxa_pct, igual às épocas);
--   * "Búzios a mais" da virada = precos.bz_virada (igual ao Búzios a mais do Réveillon 4h/7h);
--   * cliente paga neto + comissão + Búzios a mais. precos.virada (neto + comissão) é a cópia pública para o site.
-- Valor inicial (pedido do Rodrigo): neto de 7 horas do Réveillon + R$ 1.000; a Midas R$ 6.500 (o dono pediu).
-- Comissão inicial = a mesma % da Búzios no 7 horas da alta, arredondada em R$ 10; Búzios a mais inicial = o do Réveillon 7 horas.
-- Lancha sem linha 'virada' continua no cálculo antigo (7 horas do Réveillon + R$ 1.000).
-- Idempotente: só cria a linha 'virada' onde ainda não existe (não apaga o que o Rodrigo ou o dono editarem).
-- create or replace sem drop: as permissões das funções que já existem ficam como estão.

alter table public.precos add column if not exists virada integer;
alter table public.precos add column if not exists bz_virada integer;
alter table public.precos add column if not exists virada_on boolean not null default true;  -- dono liga/desliga a virada na lancha dele
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'precos_virada_ck') then
    alter table public.precos add constraint precos_virada_ck check (coalesce(virada, 0) between 0 and 50000 and coalesce(bz_virada, 0) between 0 and 20000);
  end if;
end $$;

-- 1) valor na data: a noite usa a linha 'virada' quando existe
create or replace function public._valor_na_data(l text, d date, h text, neto boolean)
 returns numeric
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare r public.precos%rowtype; h7 boolean := (h = 'dia'); h3 boolean := (h = '3h');
        suf text := case when h = 'dia' then '7' when h = '3h' then '3' else '' end;
        e jsonb; ev numeric; base text; k text; col text; v numeric; pc numeric := 0; rx numeric := 0; w int; ds jsonb; tenta text;
        vn record;
begin
  if h = 'noite' then
    -- virada (31/12, 22h às 5h): valor próprio da lancha (Rodrigo 20/12/2026)
    -- virada desligada pelo dono: sem preço para cliente (site, Lucas e vendedor não oferecem); o neto continua para reservas já feitas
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
  if not neto then
    select x.value into e from jsonb_array_elements(coalesce(r.especiais, '[]'::jsonb)) as x(value)
     where (x.value->>'de')::date <= d and d <= (x.value->>'ate')::date limit 1;
    if e is not null then ev := nullif(e->>(case when h7 then 'v7' when h3 then 'v3' else 'v4' end), '')::numeric; if ev > 0 then return ev; end if; end if;
  end if;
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
end $function$;

-- 2) precos.virada (cópia pública para o site) sempre = neto + comissão da linha 'virada'
create or replace function public.tg_precos_cheios()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  new.media      := coalesce(nullif(new.media, 0), new.baixa);
  new.alta       := coalesce(nullif(new.alta, 0), new.media);
  new.pico       := new.alta;
  new.reveillon  := new.alta;
  new.media7     := coalesce(nullif(new.media7, 0), new.baixa7);
  new.alta7      := coalesce(nullif(new.alta7, 0), new.media7);
  new.pico7      := new.alta7;
  new.reveillon7 := new.alta7;
  new.media3     := coalesce(nullif(new.media3, 0), new.baixa3);
  new.alta3      := coalesce(nullif(new.alta3, 0), new.media3);
  new.pico3      := new.alta3;
  new.reveillon3 := new.alta3;
  new.virada     := (select n.neto + coalesce(n.comissao, 0) from public.precos_neto n where n.lancha = new.lancha and n.chave = 'virada' and n.neto > 0);
  return new;
end $function$;

create or replace function public.tg_virada_site()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if coalesce(new.chave, old.chave) = 'virada' then
    update public.precos set atualizado_em = now() where lancha = coalesce(new.lancha, old.lancha); -- o gatilho precos_cheios recalcula precos.virada
  end if;
  return null;
end $function$;
revoke all on function public.tg_virada_site() from public, anon, authenticated;
drop trigger if exists virada_site on public.precos_neto;
create trigger virada_site after insert or update or delete on public.precos_neto for each row execute function public.tg_virada_site();

-- 3) valor inicial em todas as lanchas (só onde ainda não existe a linha 'virada')
do $$
declare r record; nv int; tx numeric; alvo int;
begin
  for r in
    select p.lancha, a.taxa_pct,
           public._valor_na_data(p.lancha, '2026-12-31', 'dia', true) as neto7
      from public.precos p
      left join public.precos_neto a on a.lancha = p.lancha and a.chave = 'alta7'
     where not exists (select 1 from public.precos_neto v where v.lancha = p.lancha and v.chave = 'virada')
  loop
    if not (r.neto7 > 0) then continue; end if;
    nv := case when r.lancha = 'midas' then 6500 else (round(r.neto7 / 50.0) * 50)::int + 1000 end;
    if r.lancha = 'miss-bardot' then
      tx := null;  -- a Miss Bardot é do Rodrigo: sem comissão (taxa_buzios = 0)
    else
      tx := coalesce(r.taxa_pct, case when r.lancha in ('angela','bubbles','chefe','compostela','gratidao','jc-pescador-buzios','les-zuzu','midas','pura-vida','spartana','vem-verao') then 10 else 20 end);
      alvo := (round(nv * tx / 100 / 10) * 10)::int;          -- comissão em R$ 10 redondos
      tx := round(alvo * 100.0 / nv, 2);
      if round(nv * tx / 100) <> alvo then tx := round(alvo * 100.0 / nv, 4); end if;
    end if;
    insert into public.precos_neto (lancha, chave, neto, ref, taxa_pct, atualizado_em)
    values (r.lancha, 'virada', nv, nv, tx, now());
    update public.precos set bz_virada = coalesce(bz_virada, bz_reveillon7) where lancha = r.lancha;
  end loop;
end $$;

-- 4) dono: vê e muda o neto da virada (tela "Seus valores", em Feriados > Réveillon)
-- teto do dono (Rodrigo 20/12/2026): no máximo o dobro do neto de 7 horas do Réveillon da lancha
create or replace function public.virada_teto(l text)
 returns integer
 language sql
 stable security definer
 set search_path to 'public'
as $function$ select (floor(public._valor_na_data(l, make_date(extract(year from now())::int, 12, 31), 'dia', true) * 2 / 50) * 50)::int $function$;
revoke all on function public.virada_teto(text) from public, anon;
grant execute on function public.virada_teto(text) to authenticated, service_role;

drop function if exists public.salvar_virada(text, integer);
create or replace function public.salvar_virada(l text, v integer, ligado boolean)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare a record; tx numeric; mx int := public.virada_teto(l); mudou boolean := false;
begin
  if not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'Só o dono da lancha'; end if;
  if ligado is not null and ligado is distinct from (select virada_on from precos where lancha = l) then
    update precos set virada_on = ligado, atualizado_em = now() where lancha = l;  -- reservas já feitas na virada continuam valendo
    mudou := true;
  end if;
  if v is not null then
    if v % 50 <> 0 then raise exception 'Use valores de R$ 50 em R$ 50'; end if;
    if v < 500 or (mx > 0 and v > mx) then
      raise exception 'Virada: escolha um valor entre R$ 500 e R$ % (o dobro do seu valor de 7 horas no Réveillon)', replace(to_char(mx, 'FM999,999'), ',', '.');
    end if;
    select * into a from precos_neto where lancha = l and chave = 'virada';
    if a.lancha is null then
      select taxa_pct into tx from precos_neto where lancha = l and chave = 'alta7';
      insert into precos_neto (lancha, chave, neto, ref, taxa_pct, atualizado_em) values (l, 'virada', v, v, tx, now());
      mudou := true;
    elsif a.neto is distinct from v then
      -- a comissão segue a mesma % (taxa_pct), arredondada em R$ 10 para o cliente não ver preço quebrado
      tx := case when a.taxa_pct > 0 then round(round(v * a.taxa_pct / 100 / 10) * 10 * 100.0 / v, 4) else a.taxa_pct end;
      update precos_neto set neto = v, taxa_pct = tx, atualizado_em = now() where lancha = l and chave = 'virada';
      mudou := true;
    end if;
  end if;
  -- sem precos_hist: o "Desfazer" (desfazer_netos) reaplica feriados e % a partir do histórico e apagaria os do dono numa linha só da virada
  return jsonb_build_object('mudou', mudou);
end $function$;
revoke all on function public.salvar_virada(text, integer, boolean) from public, anon;
grant execute on function public.salvar_virada(text, integer, boolean) to authenticated, service_role;

create or replace function public.meus_netos(l text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare ult timestamptz; p record;
begin
  if not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'Só o dono da lancha'; end if;
  select max(em) into ult from precos_hist where lancha = l and por = auth.uid() and desfeito_em is null;
  select * into p from precos where lancha = l;
  return jsonb_build_object(
    'itens', coalesce((select jsonb_agg(jsonb_build_object('chave', chave, 'neto', neto, 'ref', ref)) from precos_neto where lancha = l and chave in ('baixa','media','alta','baixa7','media7','alta7')), '[]'::jsonb),
    'sem_feriados', coalesce(to_jsonb(p.sem_feriados), '[]'::jsonb),
    'pct_feriado', coalesce(p.pct_feriado, 10), 'pct_reveillon', coalesce(p.pct_reveillon, 0), 'pct_reveillon7', p.pct_reveillon7,
    'pct_carnaval', coalesce(p.pct_carnaval, p.pct_reveillon, 0), 'pct_carnaval7', p.pct_carnaval7,
    'desc_semana', coalesce(p.desc_semana, '{}'::jsonb),
    'virada', (select neto from precos_neto where lancha = l and chave = 'virada'),
    'virada_on', coalesce(p.virada_on, true),
    'virada_max', public.virada_teto(l),
    'prox', null::timestamptz);
end $function$;

-- 5) lancha com a virada desligada não recebe consulta nem pedido novo para a noite de 31/12 (o que já existe fica como está)
create or replace function public.tg_virada_desligada()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if new.horario = 'noite' and exists (select 1 from public.precos p where p.lancha = new.lancha and p.virada_on = false) then
    raise exception 'Esta embarcação não faz a virada do ano. Escolha outra embarcação.';
  end if;
  return new;
end $function$;
revoke all on function public.tg_virada_desligada() from public, anon, authenticated;
drop trigger if exists virada_desligada on public.consultas;
create trigger virada_desligada before insert on public.consultas for each row execute function public.tg_virada_desligada();
drop trigger if exists virada_desligada on public.pedidos;
create trigger virada_desligada before insert on public.pedidos for each row execute function public.tg_virada_desligada();


-- conferir: Midas e Miss Bardot no dia 31/12 à noite (cliente e neto)
select lancha, public._valor_na_data(lancha, '2026-12-31', 'noite', false) cliente, public._valor_na_data(lancha, '2026-12-31', 'noite', true) neto, virada, bz_virada
  from public.precos where lancha in ('midas', 'miss-bardot');
