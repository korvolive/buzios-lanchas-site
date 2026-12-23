-- publicar: auto
-- Búzios Jet Ski (Rodrigo 23/12/2026): os jet skis do site deixam de ser de donos avulsos e passam a ser
-- de UMA empresa só, a Búzios Jet Ski (Joel), empresa legalizada em Búzios. Mesmo esquema de antes:
-- jet ski só como adicional de um passeio de lancha, horários e valores por tempo e temporada.
-- 1) jetski_empresa: uma linha só (nome, responsável, conta do dono). Sem conta ainda: os jet skis ficam sem dono e escondidos.
-- 2) Todo jet ski pertence à conta da empresa (gatilho). Trocar a conta da empresa troca o dono de todos.
-- 3) Só o administrador liga/desliga cada jet ski no site (Rodrigo: "eu ativo quantos eu quero").
-- 4) Acabou a cortesia de jet ski do dono da lancha: as cortesias são apagadas.
-- 5) Sai do ar o jet ski avulso que estava cadastrado (escondido, nunca alugado).
-- 6) Cinco jet skis da empresa já criados, escondidos, para preencher modelo, fotos e valores.
-- Idempotente.

create table if not exists public.jetski_empresa (
  id int primary key default 1 check (id = 1),
  nome text not null default 'Búzios Jet Ski',
  responsavel text,
  dono uuid references auth.users(id) on delete set null,
  atualizado_em timestamptz not null default now()
);
alter table public.jetski_empresa enable row level security;
revoke all on public.jetski_empresa from public, anon, authenticated;
grant all on public.jetski_empresa to service_role;
insert into public.jetski_empresa (id, nome, responsavel) values (1, 'Búzios Jet Ski', 'Joel') on conflict (id) do nothing;

alter table public.jetskis alter column dono drop not null;

-- todo jet ski é da empresa; sem conta da empresa, fica escondido; só o administrador liga no site
create or replace function public.tg_jetski_empresa()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  new.dono := (select e.dono from public.jetski_empresa e where e.id = 1);
  new.cortesias := '{}'::jsonb; new.cortesia_lancha := null; new.cortesia_min := 0;
  if auth.uid() is not null and not public.e_admin() then
    if tg_op = 'INSERT' then raise exception 'SO_ADMIN'; end if;
    if new.oculto is distinct from old.oculto or new.ativo is distinct from old.ativo then raise exception 'SO_ADMIN'; end if;
  end if;
  if not new.oculto and new.dono is null then raise exception 'JETSKI_SEM_EMPRESA'; end if;
  return new;
end $function$;
revoke all on function public.tg_jetski_empresa() from public, anon, authenticated;

-- nome começa com 0 para rodar antes do gatilho da cortesia (que confere o dono)
drop trigger if exists jetski_0_empresa on public.jetskis;
create trigger jetski_0_empresa before insert or update on public.jetskis
  for each row execute function public.tg_jetski_empresa();

-- conta da empresa trocada: todos os jet skis passam para ela (sem conta: todos escondidos)
create or replace function public.tg_jetski_empresa_dono()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if new.dono is distinct from old.dono then
    update public.jetskis set oculto = (oculto or new.dono is null), atualizado_em = now();
  end if;
  new.atualizado_em := now();
  return new;
end $function$;
revoke all on function public.tg_jetski_empresa_dono() from public, anon, authenticated;
drop trigger if exists jetski_empresa_dono on public.jetski_empresa;
create trigger jetski_empresa_dono before update on public.jetski_empresa
  for each row execute function public.tg_jetski_empresa_dono();

-- jet ski avulso de antes (Rafael, escondido, nunca alugado) sai do ar
delete from public.jetskis j
 where j.id = 'e1a72437-ecc9-4bbb-9268-473a12cfcb44'
   and not exists (select 1 from public.pedidos p where p.jetski = j.id)
   and not exists (select 1 from public.jetski_usos u where u.jetski = j.id);
update public.jetskis set oculto = true, ativo = false
 where id = 'e1a72437-ecc9-4bbb-9268-473a12cfcb44';

-- os que sobrarem passam pela regra nova (dono da empresa, sem cortesia)
update public.jetskis set atualizado_em = now();

-- cinco jet skis da Búzios Jet Ski, escondidos, para preencher modelo, fotos e valores
insert into public.jetskis (nome, oculto)
select 'Jet ski ' || n, true from generate_series(1, 5) n
 where not exists (select 1 from public.jetskis j where j.nome = 'Jet ski ' || n);

-- cadastrar jet ski novo: não pede mais o dono (é sempre a empresa); só o administrador liga no site
create or replace function public.jetski_salvar(p jsonb)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_id uuid := nullif(p->>'id','')::uuid; v public.jetskis; adm boolean := public.e_admin();
  k text; val text; fotos jsonb; mm int;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if v_id is null then
    if not adm then raise exception 'SO_ADMIN'; end if;
    insert into public.jetskis(nome) values (left(coalesce(nullif(trim(p->>'nome'),''),'Jet ski'),60)) returning id into v_id;
  elsif not public.pode_jetski(v_id) then raise exception 'SEM_PERMISSAO';
  end if;
  select * into v from public.jetskis where id = v_id for update;
  if p ? 'nome' then v.nome := left(coalesce(nullif(trim(p->>'nome'),''), v.nome), 60); end if;
  if p ? 'modelo' then v.modelo := nullif(left(trim(coalesce(p->>'modelo','')),60),''); end if;
  if p ? 'pessoas' then v.pessoas := greatest(1, least(3, coalesce((p->>'pessoas')::int, 2))); end if;
  if p ? 'chave_aprendiz' then v.chave_aprendiz := coalesce((p->>'chave_aprendiz')::boolean, true); end if;
  if p ? 'min_minutos' then v.min_minutos := (p->>'min_minutos')::int; end if;
  if p ? 'neto_hora' then v.neto_hora := nullif(p->>'neto_hora','')::numeric; end if;
  if p ? 'precos' then
    if jsonb_typeof(p->'precos') <> 'object' then raise exception 'PRECOS'; end if;
    for k, val in select * from jsonb_each_text(p->'precos') loop
      if k ~ '^(baixa|media|alta|reveillon):\d{2,3}$' then
        mm := split_part(k, ':', 2)::int;
        if mm < 30 or mm > 180 or mm % 30 <> 0 then raise exception 'PRECOS'; end if;
      elsif k ~ '^\d{2,3}$' then
        if k::int < 15 or k::int > 180 or k::int % 15 <> 0 then raise exception 'PRECOS'; end if;
      else raise exception 'PRECOS';
      end if;
      if val is not null and val <> '' and (val !~ '^\d+(\.\d+)?$' or val::numeric < 0 or val::numeric > 30000) then raise exception 'PRECOS'; end if;
    end loop;
    select coalesce(jsonb_object_agg(key, to_jsonb(value::numeric)), '{}'::jsonb) into v.precos
      from jsonb_each_text(p->'precos') where value is not null and value <> '';
    -- tempo maior nunca sai mais caro por minuto que um tempo menor (Rodrigo 2026-11-17: 2 h no máximo o dobro de 1 h)
    select a.e || ':' || b.m into k
      from (select split_part(key, ':', 1) e, split_part(key, ':', 2)::int m, value::numeric x from jsonb_each_text(v.precos) where key like '%:%') a
      join (select split_part(key, ':', 1) e, split_part(key, ':', 2)::int m, value::numeric x from jsonb_each_text(v.precos) where key like '%:%') b
        on b.e = a.e and b.m > a.m and a.x > 0 and b.x > 0 and b.x * a.m > a.x * b.m
      order by b.m limit 1;
    if k is not null then raise exception 'PRECO_SOBE:%', k; end if;
  end if;
  if p ? 'fotos' then
    fotos := p->'fotos';
    if jsonb_typeof(fotos) <> 'array' or jsonb_array_length(fotos) > 15 then raise exception 'FOTOS'; end if;
    if exists (select 1 from jsonb_array_elements_text(fotos) f
               where f !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/jetski-' || v_id::text || '/[A-Za-z0-9._-]+$')) then
      raise exception 'FOTOS'; end if;
    v.fotos := fotos;
  end if;
  if adm and p ? 'oculto' then v.oculto := coalesce((p->>'oculto')::boolean, true); end if;
  if adm and p ? 'ativo' then v.ativo := coalesce((p->>'ativo')::boolean, true); end if;
  update public.jetskis set nome = v.nome, modelo = v.modelo, pessoas = v.pessoas, chave_aprendiz = v.chave_aprendiz,
    min_minutos = v.min_minutos, neto_hora = v.neto_hora, precos = v.precos, fotos = v.fotos,
    oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
  where id = v_id;
  return v_id;
end $function$;
revoke all on function public.jetski_salvar(jsonb) from public, anon;
grant execute on function public.jetski_salvar(jsonb) to authenticated, service_role;

-- cortesia de jet ski na lancha acabou (Rodrigo 23/12): a função antiga recusa
create or replace function public.jetski_cortesia(p_jetski uuid, p_lancha text, p_min integer)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  raise exception 'CORTESIA_DESLIGADA';
end $function$;
