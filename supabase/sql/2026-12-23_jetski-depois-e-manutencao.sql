-- publicar: auto
-- Jet ski (Rodrigo 2026-12-23). Idempotente.
-- 1) JET SKI DEPOIS: quem já tem a lancha paga pode adicionar um jet ski da Búzios Jet Ski ao MESMO passeio, pago à parte
--    (100% por Pix), até 3 h antes da saída. Pelo site (/pagar/ do pedido) ou pelo Lucas (operador), que cria o pedido do jet ski
--    e manda o link de pagamento do passeio. Enquanto o Pix não cai, o horário do jet ski fica segurado (30 min).
--    Pagou: o jet ski entra no pedido como se tivesse sido contratado junto (mesmo repasse, mesmos avisos da empresa).
--    Pagou depois de vencer (horário já solto): não entra; o administrador devolve (aviso no app).
-- 2) MANUTENÇÃO: o Joel põe um jet ski em manutenção (a partir de um dia, até um dia ou sem data). Nesses dias o jet ski
--    não aparece livre no site nem para o Lucas. Com aluguel marcado no período, NÃO deixa (Rodrigo: ele avisa o Rodrigo
--    para trocar o jet ski do cliente antes).

-- ===================== 2) manutenção =====================
alter table public.jetskis add column if not exists manut_desde date;
alter table public.jetskis add column if not exists manut_ate date;

create or replace function public.jetski_em_manutencao(p_jetski uuid, p_data date)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.jetskis j where j.id = p_jetski and j.manut_desde is not null
                   and p_data >= j.manut_desde and (j.manut_ate is null or p_data <= j.manut_ate))
$$;
revoke all on function public.jetski_em_manutencao(uuid, date) from public;
grant execute on function public.jetski_em_manutencao(uuid, date) to anon, authenticated, service_role;

-- a regra de "ocupado" é uma só para tudo (site, Lucas, banco): dia de manutenção = ocupado o dia todo
create or replace function public.jetski_choca(p_jetski uuid, p_data date, p_ini time without time zone, p_fim time without time zone, p_lancha text, p_ignora bigint default null::bigint)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select public.jetski_em_manutencao(p_jetski, p_data) or exists (
    select 1 from public.jetski_usos u
    where u.jetski = p_jetski and u.data = p_data and u.id is distinct from p_ignora and u.removido_em is null
      and (case when u.tipo = 'uso' and p_lancha is not null and u.lancha = p_lancha
                then u.ini < p_fim and u.fim > p_ini
                else u.ini < p_fim + interval '15 minutes' and u.fim + interval '15 minutes' > p_ini end)
  )
$$;

-- o site lê os horários ocupados do dia: manutenção vem como um bloqueio do dia inteiro
create or replace function public.jetski_ocupado(p_data date)
returns table (jetski uuid, ini time without time zone, fim time without time zone, lancha text, tipo text)
language sql stable security definer set search_path to 'public' as $$
  select u.jetski, u.ini, u.fim, u.lancha, u.tipo from public.jetski_usos u
  join public.jetskis j on j.id = u.jetski
  where u.data = p_data and u.removido_em is null and j.ativo and not j.oculto
  union all
  select j.id, time '00:00', time '23:59', null::text, 'bloqueio'::text from public.jetskis j
  where j.ativo and not j.oculto and public.jetski_em_manutencao(j.id, p_data)
$$;

-- dono (ou administrador) põe/tira da manutenção. p_desde null = tira.
create or replace function public.jetski_manutencao(p_jetski uuid, p_desde date, p_ate date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date; r record;
begin
  if auth.uid() is null or not public.pode_jetski(p_jetski) then raise exception 'SEM_PERMISSAO'; end if;
  if p_desde is null then
    update public.jetskis set manut_desde = null, manut_ate = null, atualizado_em = now() where id = p_jetski;
    return jsonb_build_object('ok', true, 'manutencao', false);
  end if;
  if p_desde < hoje then p_desde := hoje; end if;
  if p_ate is not null and p_ate < p_desde then raise exception 'DATAS: o fim da manutenção vem antes do começo.'; end if;
  -- aluguel (ou jet ski segurado esperando o Pix) no período: não deixa
  select u.data, u.ini, u.lancha into r from public.jetski_usos u
   where u.jetski = p_jetski and u.removido_em is null and u.tipo = 'uso'
     and u.data >= p_desde and (p_ate is null or u.data <= p_ate)
   order by u.data, u.ini limit 1;
  if found then
    raise exception 'TEM_ALUGUEL:%', to_char(r.data, 'DD/MM/YYYY') || ' ' || to_char(r.ini, 'HH24:MI');
  end if;
  update public.jetskis set manut_desde = p_desde, manut_ate = p_ate, atualizado_em = now() where id = p_jetski;
  return jsonb_build_object('ok', true, 'manutencao', true, 'desde', p_desde, 'ate', p_ate);
end $$;
revoke all on function public.jetski_manutencao(uuid, date, date) from public, anon;
grant execute on function public.jetski_manutencao(uuid, date, date) to authenticated, service_role;

-- ===================== 1) jet ski depois =====================
create table if not exists public.jetski_extras (
  id bigint generated always as identity primary key,
  pedido bigint not null references public.pedidos(id) on delete cascade,
  jetski uuid not null references public.jetskis(id),
  jetski_min int not null,
  jetski_ini time not null,
  valor numeric not null,
  neto numeric not null,
  status text not null default 'aberto' check (status in ('aberto', 'pago', 'expirado', 'cancelado')),
  origem text not null default 'site',
  hold_id bigint,                -- linha em jetski_usos que segura o horário enquanto o Pix não cai
  criado_em timestamptz not null default now(),
  pagar_ate timestamptz not null,
  asaas_id text, pix_payload text, pix_img text, invoice_url text,
  pago_em timestamptz,
  avisado text not null default ''
);
alter table public.jetski_extras enable row level security;
create unique index if not exists jetski_extras_um_vivo on public.jetski_extras (pedido) where status in ('aberto', 'pago');
create index if not exists jetski_extras_status on public.jetski_extras (status, pagar_ate);
revoke all on public.jetski_extras from public, anon, authenticated;
grant all on public.jetski_extras to service_role;

-- pedido que pode receber jet ski depois: aprovado, sem jet ski, lancha (não escuna), passeio de dia, até 3 h antes da saída
create or replace function public._jetski_extra_pedido(p_pedido bigint, out p public.pedidos, out ini timestamp, out erro text)
returns record language plpgsql stable security definer set search_path to 'public' as $$
declare w record;
begin
  select * into p from public.pedidos where id = p_pedido;
  if p.id is null then erro := 'pedido'; return; end if;
  if p.status <> 'aprovado' or p.motivo = 'credito' then erro := 'nao_confirmado'; return; end if;
  if p.jetski is not null then erro := 'ja_tem'; return; end if;
  if exists (select 1 from public.lanchas l where l.slug = p.lancha and l.dados->>'tipo' = 'escuna') then erro := 'escuna'; return; end if;
  w := public.jetski_janela(p.horario, p.hora_ini, p.hora_fim);
  if w.ini is null or w.fim is null then erro := 'noite'; return; end if;
  ini := public.inicio_combinado(p.data, p.horario, p.hora_ini, p.bloqueio_id);
  if (now() at time zone 'America/Sao_Paulo') > ini - interval '3 hours' then erro := 'prazo'; return; end if;
end $$;
revoke all on function public._jetski_extra_pedido(bigint) from public, anon, authenticated;

create or replace function public._jetski_extra_acesso()
returns boolean language sql stable security definer set search_path to 'public' as $$
  -- dentro de função security definer o current_user é sempre o dono da função: quem chama vem do token (auth.role) ou da sessão
  select coalesce(auth.role(), '') = 'service_role' or session_user in ('postgres', 'supabase_admin')
      or public.e_admin() or coalesce(public.papel_painel() = 'operador', false)
$$;
revoke all on function public._jetski_extra_acesso() from public, anon, authenticated;

-- opções de jet ski para um pedido já pago: só jet skis no site, livres, com tempos e horários de início
create or replace function public.jetski_extra_opcoes(p_pedido bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare x record; r jsonb := '[]'::jsonb; j public.jetskis; tab jsonb; m int; liv text[]; ab public.jetski_extras;
begin
  if not public._jetski_extra_acesso() then raise exception 'Sem acesso'; end if;
  x := public._jetski_extra_pedido(p_pedido);
  select * into ab from public.jetski_extras where pedido = p_pedido and status in ('aberto', 'pago') order by id desc limit 1;
  if x.erro is not null then
    return jsonb_build_object('pode', false, 'motivo', x.erro, 'extra', case when ab.id is not null then to_jsonb(ab) - 'pix_img' end);
  end if;
  for j in select * from public.jetskis y where y.ativo and not y.oculto and (y.neto_hora is not null or y.precos <> '{}'::jsonb) order by y.criado_em loop
    tab := '[]'::jsonb;
    for m in select g from generate_series(30, 180, 30) g where public.jetski_neto(j, g, (x.p).data) > 0 loop
      -- o horário segurado por um pedido aberto deste mesmo passeio não conta como ocupado (o cliente pode trocar a escolha)
      liv := public._jetski_livres(j.id, (x.p).data, (x.p).lancha, (x.p).horario, (x.p).hora_ini, (x.p).hora_fim, m);
      if ab.id is not null and ab.status = 'aberto' and ab.jetski = j.id then
        select coalesce(array_agg(to_char(make_time(s / 60, s % 60, 0), 'HH24:MI') order by s), '{}') into liv
          from public.jetski_janela((x.p).horario, (x.p).hora_ini, (x.p).hora_fim) w, generate_series(w.ini + 60, w.fim - 60 - m, 30) s
         where not public.jetski_choca(j.id, (x.p).data, make_time(s / 60, s % 60, 0), make_time(s / 60, s % 60, 0) + make_interval(mins => m), (x.p).lancha, ab.hold_id);
      end if;
      if coalesce(array_length(liv, 1), 0) = 0 then continue; end if;
      tab := tab || jsonb_build_array(jsonb_build_object('min', m, 'tempo', public.jetski_min_txt(m),
        'valor', public.jetski_valor(public.jetski_neto(j, m, (x.p).data)), 'livres', to_jsonb(liv)));
    end loop;
    if jsonb_array_length(tab) = 0 then continue; end if;
    r := r || jsonb_build_array(jsonb_build_object('id', j.id, 'nome', j.nome, 'modelo', j.modelo, 'fotos', coalesce(j.fotos, '[]'::jsonb), 'tabela', tab));
  end loop;
  return jsonb_build_object('pode', jsonb_array_length(r) > 0, 'motivo', case when jsonb_array_length(r) = 0 then 'sem_livre' end,
    'pedido', (x.p).id, 'lancha', (x.p).lancha, 'data', (x.p).data, 'jetskis', r,
    'prazo', to_char(x.ini - interval '3 hours', 'YYYY-MM-DD"T"HH24:MI'),
    'extra', case when ab.id is not null then to_jsonb(ab) - 'pix_img' end,
    'regras', 'jet ski pago à parte (Pix), até 3 h antes da saída; começa 1 h depois da saída e termina 1 h antes da volta; sempre com instrutor da Búzios Jet Ski');
end $$;
revoke all on function public.jetski_extra_opcoes(bigint) from public, anon;
grant execute on function public.jetski_extra_opcoes(bigint) to authenticated, service_role;

-- cria (ou troca) o pedido do jet ski e segura o horário por até 30 min. Devolve o id, o valor e o link de pagamento do passeio
create or replace function public.jetski_extra_criar(p_pedido bigint, p_jetski uuid, p_min int, p_ini text, p_origem text default 'site')
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare x record; j public.jetskis; ab public.jetski_extras; n numeric; a int; w record; t time; h bigint; novo bigint; ate timestamptz; tk text;
begin
  if not public._jetski_extra_acesso() then raise exception 'Sem acesso'; end if;
  perform 1 from public.pedidos where id = p_pedido for update;
  x := public._jetski_extra_pedido(p_pedido);
  if x.erro is not null then raise exception 'JETSKI_DEPOIS_%', upper(x.erro); end if;
  select * into j from public.jetskis where id = p_jetski;
  if j.id is null or not j.ativo or j.oculto then raise exception 'JETSKI_INDISPONIVEL: este jet ski não está disponível.'; end if;
  n := public.jetski_neto(j, p_min, (x.p).data);
  if n is null or n <= 0 then raise exception 'JETSKI_TEMPO: esse tempo de jet ski não está à venda nessa data.'; end if;
  if coalesce(p_ini, '') !~ '^\d{1,2}:\d{2}' then raise exception 'JETSKI_HORARIO: escolha o horário do jet ski.'; end if;
  t := substr(p_ini, 1, 5)::time;
  w := public.jetski_janela((x.p).horario, (x.p).hora_ini, (x.p).hora_fim);
  a := extract(epoch from t)::int / 60;
  if a % 30 <> 0 or a < w.ini + 60 or a + p_min > w.fim - 60 then
    raise exception 'JETSKI_JANELA: o jet ski começa 1 h depois da saída e termina 1 h antes da volta (início de 30 em 30 min).'; end if;
  -- troca de escolha: o pedido aberto anterior sai (solta o horário); pedido já pago: não cria outro
  select * into ab from public.jetski_extras where pedido = p_pedido and status in ('aberto', 'pago') order by id desc limit 1 for update;
  if ab.status = 'pago' then raise exception 'JETSKI_DEPOIS_JA_TEM'; end if;
  if ab.id is not null then
    if ab.asaas_id is not null then raise exception 'JETSKI_DEPOIS_PAGANDO: já tem um Pix do jet ski gerado; pague esse ou espere ele vencer.'; end if;
    update public.jetski_usos set removido_em = now() where id = ab.hold_id and removido_em is null;
    update public.jetski_extras set status = 'cancelado' where id = ab.id;
  end if;
  ate := least(now() + interval '30 minutes', (x.ini - interval '2 hours') at time zone 'America/Sao_Paulo');
  begin
    insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, bloqueio_id, minutos, valor, neto, obs)
      values (j.id, (x.p).data, t, t + make_interval(mins => p_min), 'uso', (x.p).lancha, (x.p).bloqueio_id, p_min,
              public.jetski_valor(n), n, 'jet ski depois: esperando o Pix')
      returning id into h;
  exception when raise_exception then
    raise exception 'JETSKI_OCUPADO: esse jet ski acabou de ser reservado nesse horário. Escolha outro horário ou outro jet ski.';
  end;
  insert into public.jetski_extras (pedido, jetski, jetski_min, jetski_ini, valor, neto, origem, hold_id, pagar_ate)
    values (p_pedido, j.id, p_min, t, public.jetski_valor(n), n, left(coalesce(p_origem, 'site'), 20), h, ate)
    returning id into novo;
  update public.jetski_usos set obs = 'jet ski depois #' || novo || ': esperando o Pix' where id = h;
  select c.token into tk from public.pagamentos_pp c where c.pedido = p_pedido;
  return jsonb_build_object('ok', true, 'id', novo, 'jetski', j.nome, 'modelo', j.modelo, 'tempo', public.jetski_min_txt(p_min),
    'inicio', to_char(t, 'HH24:MI'), 'fim', to_char(t + make_interval(mins => p_min), 'HH24:MI'), 'valor', public.jetski_valor(n),
    'pagar_ate', ate, 'link', case when tk is not null then 'https://www.lanchaembuzios.com.br/pagar/?p=' || p_pedido || '&k=' || tk end);
end $$;
revoke all on function public.jetski_extra_criar(bigint, uuid, int, text, text) from public, anon;
grant execute on function public.jetski_extra_criar(bigint, uuid, int, text, text) to authenticated, service_role;

-- pagou (servidor, depois de conferir no Asaas): o jet ski entra no pedido com o valor combinado
create or replace function public.jetski_extra_pago(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare u public.jetski_extras; p public.pedidos;
begin
  if coalesce(auth.role(), '') <> 'service_role' and session_user not in ('postgres', 'supabase_admin') then raise exception 'Sem acesso'; end if;
  select * into u from public.jetski_extras where id = p_id for update;
  if u.id is null then return jsonb_build_object('erro', 'extra'); end if;
  if u.status = 'pago' then return jsonb_build_object('ok', true, 'ja', true); end if;
  select * into p from public.pedidos where id = u.pedido for update;
  -- venceu/cancelado (horário solto) ou o pedido mudou: registra o pagamento para devolver; não entra na reserva
  if u.status <> 'aberto' or p.status <> 'aprovado' or p.jetski is not null
     or not exists (select 1 from public.jetski_usos x where x.id = u.hold_id and x.removido_em is null) then
    update public.jetski_extras set pago_em = coalesce(pago_em, now()) where id = u.id;
    if u.status = 'aberto' then
      update public.jetski_usos set removido_em = now() where id = u.hold_id and removido_em is null;
      update public.jetski_extras set status = 'cancelado' where id = u.id;
    end if;
    return jsonb_build_object('ok', true, 'aviso', 'devolver', 'status', u.status);
  end if;
  update public.jetski_extras set status = 'pago', pago_em = coalesce(pago_em, now()) where id = u.id;
  begin
    -- o horário segurado vira o uso do pedido (o gatilho do pedido atualiza esta mesma linha)
    update public.jetski_usos set pedido_id = u.pedido, obs = 'jet ski depois #' || u.id where id = u.hold_id;
    update public.pedidos set jetski = u.jetski, jetski_min = u.jetski_min, jetski_ini = u.jetski_ini, jetski_cortesia = null, atualizado_em = now() where id = u.pedido;
    -- valor combinado no Pix (o dono pode ter mexido no preço nesses minutos)
    update public.pedidos set jetski_valor = u.valor, jetski_neto = u.neto where id = u.pedido;
  exception when others then
    raise warning 'jetski_extra_pago %: %', u.id, sqlerrm;
    return jsonb_build_object('ok', true, 'aviso', 'conferir', 'erro_banco', left(sqlerrm, 160));
  end;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.jetski_extra_pago(bigint) from public, anon, authenticated;
grant execute on function public.jetski_extra_pago(bigint) to service_role;

-- robô: vence quem não pagou a tempo e solta o horário
create or replace function public.jetski_extras_vencer()
returns int language plpgsql security definer set search_path to 'public' as $$
declare n int := 0; r record;
begin
  if coalesce(auth.role(), '') <> 'service_role' and session_user not in ('postgres', 'supabase_admin') then raise exception 'Sem acesso'; end if;
  for r in select * from public.jetski_extras where status = 'aberto' and pago_em is null and now() > pagar_ate for update skip locked loop
    update public.jetski_usos set removido_em = now() where id = r.hold_id and removido_em is null;
    update public.jetski_extras set status = 'expirado' where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.jetski_extras_vencer() from public, anon, authenticated;
grant execute on function public.jetski_extras_vencer() to service_role;

-- ===================== 3) troca do jet ski do cliente (Rodrigo 2026-12-23, "pode fazer") =====================
-- Jet ski quebrou e tem aluguel: o Joel (ou o administrador) troca por outro jet ski LIVRE no mesmo horário e com preço IGUAL OU
-- MAIOR para o mesmo tempo. O cliente não paga nada a mais e o Joel recebe o mesmo valor. O cliente recebe uma mensagem automática
-- (notificar jetAvisos). Sem opção igual ou melhor: não troca (o Joel avisa o Rodrigo).
create table if not exists public.jetski_trocas (
  id bigint generated always as identity primary key,
  pedido bigint not null references public.pedidos(id) on delete cascade,
  de uuid not null references public.jetskis(id),
  para uuid not null references public.jetskis(id),
  superior boolean not null default false,
  por uuid,
  em timestamptz not null default now(),
  avisado_em timestamptz
);
alter table public.jetski_trocas enable row level security;
revoke all on public.jetski_trocas from public, anon, authenticated;
grant all on public.jetski_trocas to service_role;

-- o gatilho do pedido devolve a troca de jet ski feita por quem não é administrador; a troca pela função abaixo passa
do $$
declare d text; a text;
begin
  d := pg_get_functiondef('public.tg_pedido_jetski()'::regprocedure);
  if position('app.jetski_troca' in d) = 0 then
    a := E'and auth.uid() is not null and not public.e_admin() then\n      new.jetski := old.jetski;';
    if position(a in d) = 0 then raise exception 'jetski troca: trecho do gatilho não achado'; end if;
    d := replace(d, a, E'and auth.uid() is not null and not public.e_admin() and coalesce(current_setting(''app.jetski_troca'', true), '''') <> ''1'' then\n      new.jetski := old.jetski;');
    execute d;
  end if;
end $$;

create or replace function public._jetski_troca_lista(p public.pedidos)
returns table (id uuid, nome text, modelo text, neto numeric, superior boolean)
language sql stable security definer set search_path to 'public' as $$
  with base as (select coalesce(p.jetski_neto, public.jetski_neto(j0, p.jetski_min, p.data), 0) as neto0
                  from public.jetskis j0 where j0.id = p.jetski),
       uso as (select u.id from public.jetski_usos u where u.pedido_id = p.id and u.removido_em is null limit 1)
  select j.id, j.nome, j.modelo, public.jetski_neto(j, p.jetski_min, p.data), public.jetski_neto(j, p.jetski_min, p.data) > b.neto0 + 0.005
    from public.jetskis j, base b
   where j.id <> p.jetski and j.ativo and not j.oculto and p.jetski_min is not null
     and public.jetski_neto(j, p.jetski_min, p.data) >= b.neto0 - 0.005
     and not public.jetski_choca(j.id, p.data, p.jetski_ini, p.jetski_ini + make_interval(mins => p.jetski_min + coalesce(p.jetski_cortesia, 0)), p.lancha, (select id from uso))
   order by public.jetski_neto(j, p.jetski_min, p.data), j.criado_em
$$;
revoke all on function public._jetski_troca_lista(public.pedidos) from public, anon, authenticated;

-- aluguéis do jet ski num período (para a manutenção) com as opções de troca de cada um
create or replace function public.jetski_trocas_opcoes(p_jetski uuid, p_desde date, p_ate date default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare r jsonb := '[]'::jsonb; x record; p public.pedidos; ops jsonb;
begin
  if auth.uid() is null or not public.pode_jetski(p_jetski) then raise exception 'SEM_PERMISSAO'; end if;
  for x in select u.id, u.data, u.ini, u.fim, u.lancha, u.pedido_id from public.jetski_usos u
            where u.jetski = p_jetski and u.removido_em is null and u.tipo = 'uso'
              and u.data >= greatest(coalesce(p_desde, current_date), (now() at time zone 'America/Sao_Paulo')::date)
              and (p_ate is null or u.data <= p_ate)
            order by u.data, u.ini loop
    p := null; ops := '[]'::jsonb;
    if x.pedido_id is not null then
      select * into p from public.pedidos where id = x.pedido_id;
      if p.id is not null and p.status in ('aprovado', 'pendente') and p.jetski = p_jetski and p.jetski_repasse is null and p.jetski_repasse2 is null then
        select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'nome', o.nome, 'modelo', o.modelo, 'superior', o.superior)), '[]'::jsonb) into ops
          from public._jetski_troca_lista(p) o;
      end if;
    end if;
    r := r || jsonb_build_array(jsonb_build_object('uso', x.id, 'pedido', x.pedido_id, 'data', x.data, 'ini', to_char(x.ini, 'HH24:MI'), 'fim', to_char(x.fim, 'HH24:MI'),
      'lancha', (select l.nome from public.lanchas l where l.slug = x.lancha), 'troca', p.id is not null and p.jetski = p_jetski and p.jetski_repasse is null and p.jetski_repasse2 is null, 'opcoes', ops));
  end loop;
  return r;
end $$;
revoke all on function public.jetski_trocas_opcoes(uuid, date, date) from public, anon;
grant execute on function public.jetski_trocas_opcoes(uuid, date, date) to authenticated;

create or replace function public.jetski_trocar(p_pedido bigint, p_novo uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; o record; vv numeric; nn numeric;
begin
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.jetski is null then raise exception 'SEM_JETSKI'; end if;
  if auth.uid() is null or not public.pode_jetski(p.jetski) then raise exception 'SEM_PERMISSAO'; end if;
  if p.status not in ('aprovado', 'pendente') or p.data < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'PEDIDO_FECHADO'; end if;
  -- a empresa já recebeu parte deste aluguel (2 h antes da saída): a troca fica com o administrador (o repasse não pode sair duas vezes)
  if p.jetski_repasse is not null or p.jetski_repasse2 is not null then raise exception 'JA_REPASSADO'; end if;
  select * into o from public._jetski_troca_lista(p) x where x.id = p_novo;
  if o.id is null then raise exception 'SEM_TROCA: esse jet ski não está livre nesse horário ou é mais barato que o contratado.'; end if;
  vv := p.jetski_valor; nn := p.jetski_neto;
  perform set_config('app.jetski_troca', '1', true);
  update public.pedidos set jetski = p_novo, atualizado_em = now() where id = p_pedido;
  -- o cliente não paga a mais e a empresa recebe o mesmo valor
  update public.pedidos set jetski_valor = vv, jetski_neto = nn where id = p_pedido;
  perform set_config('app.jetski_troca', '', true);
  insert into public.jetski_trocas (pedido, de, para, superior, por) values (p_pedido, p.jetski, p_novo, o.superior, auth.uid());
  return jsonb_build_object('ok', true, 'para', o.nome, 'superior', o.superior);
end $$;
revoke all on function public.jetski_trocar(bigint, uuid) from public, anon;
grant execute on function public.jetski_trocar(bigint, uuid) to authenticated;

-- modelos novos de WhatsApp do cliente (jet_depois_cliente, jet_trocado_*): libera a criação na próxima rodada do notificar
update public.resgate_config set foto_modelo_em = null where id = 1;

-- troca dos aluguéis + manutenção numa operação só: se uma troca falhar, nada muda (nem as trocas anteriores)
create or replace function public.jetski_manutencao_trocando(p_jetski uuid, p_desde date, p_ate date, p_trocas jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare x jsonb;
begin
  if auth.uid() is null or not public.pode_jetski(p_jetski) then raise exception 'SEM_PERMISSAO'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_trocas, '[]'::jsonb)) loop
    if not exists (select 1 from public.pedidos where id = (x->>'pedido')::bigint and jetski = p_jetski) then raise exception 'SEM_JETSKI'; end if;
    perform public.jetski_trocar((x->>'pedido')::bigint, (x->>'para')::uuid);
  end loop;
  return public.jetski_manutencao(p_jetski, p_desde, p_ate);
end $$;
revoke all on function public.jetski_manutencao_trocando(uuid, date, date, jsonb) from public, anon;
grant execute on function public.jetski_manutencao_trocando(uuid, date, date, jsonb) to authenticated;

-- botão "Adicionar jet ski" no app do cliente: o link da página do pedido (só do próprio cliente)
create or replace function public.meu_link_pagar(p_pedido bigint)
returns text language sql stable security definer set search_path to 'public' as $$
  select 'https://www.lanchaembuzios.com.br/pagar/?p=' || p.id || '&k=' || c.token
    from public.pedidos p join public.pagamentos_pp c on c.pedido = p.id
   where p.id = p_pedido and p.cliente = auth.uid() and c.token is not null
$$;
revoke all on function public.meu_link_pagar(bigint) from public, anon;
grant execute on function public.meu_link_pagar(bigint) to authenticated;
