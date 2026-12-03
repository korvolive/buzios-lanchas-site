-- publicar: auto
-- Rodrigo 2026-12-03: o bot do Telegram da KORVO Crew (@KorvoCrewBot, workflow n8n) passa a guardar membros,
-- indicações e sorteios num banco de verdade, antes do tráfego pago. Antes ficava na memória do workflow do n8n,
-- que pode perder cadastro quando duas pessoas mandam mensagem ao mesmo tempo.
-- Segurança:
--   - tabelas com RLS ligado e SEM política: ninguém lê nem escreve direto pela API;
--   - o n8n fala só pela função korvo_crew_api, que confere uma chave (aqui fica só o hash SHA-256 dela;
--     a chave em si fica no n8n) e faz cada operação de forma atômica;
--   - a mesma conta MT5 não pode estar em dois membros ativos (índice único), nem com mensagens simultâneas;
--   - o sorteio só é anunciado uma vez por mês (confirmar é idempotente).
-- Idempotente.

create table if not exists public.korvo_crew_membros (
  tg_id      text primary key,
  nome       text not null default '',
  username   text not null default '',
  idioma     text not null default 'en' check (idioma in ('pt','en','es')),
  status     text not null default 'new' check (status in ('new','ok','no')),
  conta      text check (conta ~ '^[0-9]{5,12}$'),
  ref        text references public.korvo_crew_membros(tg_id) on delete set null,
  refs       integer not null default 0 check (refs >= 0),
  criado     timestamptz not null default now(),
  atualizado timestamptz not null default now(),
  aprovado   timestamptz
);
create unique index if not exists korvo_crew_membros_conta_ok on public.korvo_crew_membros (conta) where status = 'ok';
create index if not exists korvo_crew_membros_conta on public.korvo_crew_membros (conta);
create index if not exists korvo_crew_membros_ref on public.korvo_crew_membros (ref);

create table if not exists public.korvo_crew_config (
  chave      text primary key,
  valor      jsonb,
  atualizado timestamptz not null default now()
);

create table if not exists public.korvo_crew_sorteios (
  mes        text primary key check (mes ~ '^[0-9]{4}-[0-9]{2}$'),
  tentados   text[] not null default '{}',
  atual      text,
  chances    integer,
  feito      boolean not null default false,
  vencedor   text,
  conta      text,
  iniciado   timestamptz not null default now(),
  confirmado timestamptz
);

alter table public.korvo_crew_membros  enable row level security;
alter table public.korvo_crew_config   enable row level security;
alter table public.korvo_crew_sorteios enable row level security;
revoke all on public.korvo_crew_membros, public.korvo_crew_config, public.korvo_crew_sorteios from anon, authenticated;

-- linha de membro em json (sem expor nada além do necessário ao bot)
create or replace function public._kc_json(m public.korvo_crew_membros)
 returns jsonb language sql stable set search_path to 'public'
as $f$
  select case when m.tg_id is null then null else jsonb_build_object(
    'uid', m.tg_id, 'name', m.nome, 'username', m.username, 'lang', m.idioma, 'status', m.status,
    'conta', m.conta, 'ref', m.ref, 'refs', m.refs) end
$f$;
revoke all on function public._kc_json(public.korvo_crew_membros) from public, anon, authenticated;

-- sorteia (peso 1 + indicados) entre os membros ativos ainda não tentados neste mês
create or replace function public._kc_sortear(p_mes text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $f$
declare s public.korvo_crew_sorteios; v_total int; v_alvo int; v_uid text;
begin
  select * into s from korvo_crew_sorteios where mes = p_mes for update;
  if not found or s.feito then return jsonb_build_object('ok', false, 'motivo', 'sem_sorteio'); end if;
  select coalesce(sum(1 + refs), 0) into v_total from korvo_crew_membros
   where status = 'ok' and not (tg_id = any (s.tentados));
  if v_total = 0 then
    update korvo_crew_sorteios set feito = true, atual = null where mes = p_mes;
    return jsonb_build_object('ok', false, 'motivo', 'vazio');
  end if;
  v_alvo := floor(random() * v_total)::int;
  select tg_id into v_uid from (
    select tg_id, sum(1 + refs) over (order by tg_id) as acum
      from korvo_crew_membros where status = 'ok' and not (tg_id = any (s.tentados))
  ) x where acum > v_alvo order by acum limit 1;
  update korvo_crew_sorteios set atual = v_uid, chances = v_total where mes = p_mes;
  return jsonb_build_object('ok', true, 'chances', v_total,
    'membro', (select public._kc_json(m) from korvo_crew_membros m where tg_id = v_uid));
end $f$;
revoke all on function public._kc_sortear(text) from public, anon, authenticated;

create or replace function public.korvo_crew_api(p_chave text, p_op text, p_args jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $f$
declare
  a jsonb := coalesce(p_args, '{}'::jsonb);
  v_uid text := nullif(a->>'uid', '');
  m public.korvo_crew_membros;
  p public.korvo_crew_membros;
  s public.korvo_crew_sorteios;
  v_conta text;
  v_lang text;
begin
  if p_chave is null or encode(extensions.digest(p_chave, 'sha256'), 'hex')
       <> 'b658d1829d459b1fcf1e92001f32faba48f43958576a93e8a3b13b298a4dfefc' then
    raise exception 'chave invalida' using errcode = '42501';
  end if;

  -- cria ou atualiza nome/@ (idioma só na primeira vez)
  if p_op = 'tocar' then
    if v_uid is null or v_uid !~ '^[0-9]{1,20}$' then raise exception 'uid invalido'; end if;
    v_lang := case when a->>'lang' in ('pt','en','es') then a->>'lang' else 'en' end;
    insert into korvo_crew_membros (tg_id, nome, username, idioma)
      values (v_uid, left(coalesce(a->>'name',''), 120), left(coalesce(a->>'username',''), 64), v_lang)
    on conflict (tg_id) do update set nome = excluded.nome, username = excluded.username, atualizado = now()
    returning * into m;
    return public._kc_json(m);

  elsif p_op = 'membro' then
    select * into m from korvo_crew_membros where tg_id = v_uid;
    return public._kc_json(m);

  -- quem indicou (só antes de entrar, só uma vez, nunca a si mesmo, indicador precisa existir)
  elsif p_op = 'indicado_por' then
    update korvo_crew_membros set ref = a->>'ref', atualizado = now()
     where tg_id = v_uid and ref is null and status = 'new' and a->>'ref' <> v_uid
       and exists (select 1 from korvo_crew_membros where tg_id = a->>'ref')
    returning * into m;
    if not found then select * into m from korvo_crew_membros where tg_id = v_uid; end if;
    return public._kc_json(m);

  -- entra na Crew com a conta MT5: atômico, sem conta repetida, conta +1 indicado uma vez só
  elsif p_op = 'aprovar' then
    v_conta := a->>'conta';
    if v_conta !~ '^[0-9]{5,12}$' then return jsonb_build_object('ok', false, 'motivo', 'conta_invalida'); end if;
    select * into m from korvo_crew_membros where tg_id = v_uid for update;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'sem_membro'); end if;
    if m.status = 'ok' then return jsonb_build_object('ok', false, 'motivo', 'ja_membro', 'membro', public._kc_json(m)); end if;
    if exists (select 1 from korvo_crew_membros where conta = v_conta and status = 'ok' and tg_id <> v_uid) then
      return jsonb_build_object('ok', false, 'motivo', 'conta_repetida');
    end if;
    begin
      update korvo_crew_membros set status = 'ok', conta = v_conta, aprovado = now(), atualizado = now()
       where tg_id = v_uid returning * into m;
    exception when unique_violation then
      return jsonb_build_object('ok', false, 'motivo', 'conta_repetida');
    end;
    if m.ref is not null then
      update korvo_crew_membros set refs = refs + 1, atualizado = now() where tg_id = m.ref returning * into p;
    end if;
    return jsonb_build_object('ok', true, 'membro', public._kc_json(m), 'indicador', public._kc_json(p));

  elsif p_op = 'por_conta' then
    select * into m from korvo_crew_membros where conta = a->>'conta' order by (status = 'ok') desc, atualizado desc limit 1;
    return public._kc_json(m);

  elsif p_op = 'excluir' then
    update korvo_crew_membros set status = 'no', atualizado = now()
     where tg_id = (select tg_id from korvo_crew_membros where conta = a->>'conta' order by (status = 'ok') desc limit 1)
    returning * into m;
    return public._kc_json(m);

  elsif p_op = 'contagem' then
    return (select jsonb_build_object(
      'ok', count(*) filter (where status = 'ok'),
      'no', count(*) filter (where status = 'no'),
      'new', count(*) filter (where status = 'new'),
      'chances', coalesce(sum(1 + refs) filter (where status = 'ok'), 0)) from korvo_crew_membros);

  elsif p_op = 'config_ler' then
    return (select valor from korvo_crew_config where chave = a->>'chave');

  elsif p_op = 'config_gravar' then
    insert into korvo_crew_config (chave, valor) values (a->>'chave', a->'valor')
    on conflict (chave) do update set valor = excluded.valor, atualizado = now();
    return a->'valor';

  -- sorteio do mês: começa uma vez só por mês e já sorteia
  elsif p_op = 'sorteio_iniciar' then
    insert into korvo_crew_sorteios (mes) values (a->>'mes') on conflict (mes) do nothing;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'ja_iniciado'); end if;
    return public._kc_sortear(a->>'mes');

  elsif p_op = 'sorteio' then
    select * into s from korvo_crew_sorteios where mes = a->>'mes';
    return case when not found then null else to_jsonb(s) end;

  -- admin: ganhador fora do IB -> sai do sorteio e sorteia outro
  elsif p_op = 'sorteio_descartar' then
    update korvo_crew_sorteios set tentados = array_append(tentados, v_uid), atual = null
     where mes = a->>'mes' and atual = v_uid and not feito;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'resolvido'); end if;
    update korvo_crew_membros set status = 'no', atualizado = now() where tg_id = v_uid;
    return public._kc_sortear(a->>'mes');

  -- admin: ganhador confirmado no IB (só a primeira confirmação vale)
  elsif p_op = 'sorteio_confirmar' then
    update korvo_crew_sorteios set feito = true, vencedor = v_uid, confirmado = now(),
           conta = (select conta from korvo_crew_membros where tg_id = v_uid)
     where mes = a->>'mes' and atual = v_uid and not feito
    returning * into s;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'resolvido'); end if;
    return jsonb_build_object('ok', true, 'membro', (select public._kc_json(x) from korvo_crew_membros x where tg_id = v_uid));

  -- sorteio manual pelo admin (/sorteio): sorteia sem fechar o mês
  elsif p_op = 'sortear_avulso' then
    return (with pool as (select tg_id, sum(1 + refs) over (order by tg_id) acum, sum(1 + refs) over () tot
                            from korvo_crew_membros where status = 'ok'),
                 alvo as (select floor(random() * max(tot))::int v from pool)
            select jsonb_build_object('chances', p2.tot, 'membro', (select public._kc_json(x) from korvo_crew_membros x where tg_id = p2.tg_id))
              from pool p2, alvo where p2.acum > alvo.v order by p2.acum limit 1);
  end if;

  raise exception 'operacao desconhecida: %', p_op;
end $f$;

revoke all on function public.korvo_crew_api(text, text, jsonb) from public;
grant execute on function public.korvo_crew_api(text, text, jsonb) to anon, authenticated, service_role;
