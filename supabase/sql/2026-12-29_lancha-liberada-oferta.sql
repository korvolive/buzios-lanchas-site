-- publicar: auto
-- 29/12/2026 (Rodrigo): o dono da Menino da Ilha liberou o dia 30/12 por cancelamento e mandamos à mão a oferta a quem
-- tinha pedido 30/12 e ainda estava na janela de 24h. Rodrigo: "a gente consegue fazer isso automaticamente daqui pra
-- frente? ... caso o dono libere a lancha no site" + "apenas pra clientes interessados dentro do prazo de 24 horas".
--
-- Como funciona:
--  1) Trigger em bloqueios (AFTER DELETE): quando uma PESSOA (dono ou administrador logado) apaga um bloqueio de hoje até
--     +60 dias, grava a vaga em lanchas_liberadas. Não conta: pré-reserva vencida apagada pela rotina (sem usuário),
--     funções do servidor (service_role) e o robô do painel (operador, ex.: troca de lancha do Lucas).
--  2) liberacao_fila() (VPS, operador): entrega as vagas com 3 minutos ou mais (junta manhã+tarde apagadas juntas e dá
--     tempo de o dono desfazer), já com os horários que CONTINUAM livres e o preço de tabela de cada um.
--  3) liberacao_candidatos(lancha, data): quem recebeu cotação (qualquer lancha) para aquela data nos últimos 30 dias e
--     não fechou nada depois (mesmas regras do resgate), sem consulta/pré-reserva lançada depois da cotação e sem oferta
--     de vaga liberada já feita para aquela data. A VPS confere o resto na conversa: janela de 24h aberta, tamanho do
--     grupo cabe na lancha, não recusou/desistiu/fechou com outro, não está em atendimento manual.
--  4) liberacao_oferta_marcar(): a VPS grava cada envio ou pulo (1 oferta por cliente e data, nunca repete).
-- Idempotente.

create table if not exists public.lanchas_liberadas (
  id bigserial primary key,
  em timestamptz not null default now(),
  quem uuid,
  bloqueio_id bigint,
  lancha text not null,
  data date not null,
  horario text not null,
  status text not null default 'nova' check (status in ('nova','tratando','tratada','erro')),
  tratada_em timestamptz,
  resultado text
);
create index if not exists lanchas_liberadas_status on public.lanchas_liberadas (status, em);
alter table public.lanchas_liberadas enable row level security;
revoke all on public.lanchas_liberadas from public, anon, authenticated;

create table if not exists public.ofertas_liberacao (
  id bigserial primary key,
  criado_em timestamptz not null default now(),
  liberacao_id bigint references public.lanchas_liberadas(id),
  tel text not null check (tel ~ '^\d{10,16}$'),
  lancha text not null,
  data date not null,
  status text not null check (status in ('enviado','pulado','erro')),
  motivo text,
  texto text
);
-- 1 oferta enviada por cliente e data, nunca repete
create unique index if not exists ofertas_liberacao_um on public.ofertas_liberacao (right(tel, 10), data) where status = 'enviado';
create index if not exists ofertas_liberacao_data on public.ofertas_liberacao (data, criado_em);
alter table public.ofertas_liberacao enable row level security;
revoke all on public.ofertas_liberacao from public, anon, authenticated;

-- 1) trigger -----------------------------------------------------------------------------------------------------------
create or replace function public.tg_lancha_liberada()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  begin
    if auth.uid() is not null
       and coalesce(auth.role(), '') <> 'service_role'
       and coalesce(public.papel_painel(), '') <> 'operador'
       and old.data between hoje and hoje + 60
       and old.horario in ('manha','tarde','dia') then
      insert into public.lanchas_liberadas (quem, bloqueio_id, lancha, data, horario)
      values (auth.uid(), old.id, old.lancha, old.data, old.horario);
    end if;
  exception when others then
    raise warning 'lancha liberada: %', sqlerrm;  -- nunca impede apagar o bloqueio
  end;
  return null;
end $function$;
revoke execute on function public.tg_lancha_liberada() from public, anon, authenticated;

drop trigger if exists zz_lancha_liberada on public.bloqueios;
create trigger zz_lancha_liberada after delete on public.bloqueios
  for each row execute function public.tg_lancha_liberada();

-- permissão: administrador, operador do painel (robô da VPS) ou servidor -------------------------------------------------
create or replace function public._liberacao_pode()
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or coalesce(auth.role() = 'service_role', false);
$function$;
revoke execute on function public._liberacao_pode() from public, anon;
grant execute on function public._liberacao_pode() to authenticated, service_role;

-- 2) fila da VPS -------------------------------------------------------------------------------------------------------
create or replace function public.liberacao_fila()
 returns table(ids bigint[], lancha text, nome_lancha text, pes text, capacidade int, data date, horarios jsonb)
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
#variable_conflict use_column
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not public._liberacao_pode() then raise exception 'sem permissão' using errcode = '42501'; end if;
  -- 'tratando' parado há mais de 20 min (VPS caiu no meio) vira erro: nunca reprocessa sozinho
  update public.lanchas_liberadas set status = 'erro', resultado = 'tratamento interrompido', tratada_em = now()
   where status = 'tratando' and tratada_em < now() - interval '20 minutes';
  -- vaga de data que já passou: encerra sem nada
  update public.lanchas_liberadas set status = 'tratada', resultado = 'data passou', tratada_em = now()
   where status = 'nova' and data < hoje;
  return query
  with pegar as (
    update public.lanchas_liberadas l set status = 'tratando', tratada_em = now()
     where l.id in (select x.id from public.lanchas_liberadas x
                     where x.status = 'nova' and x.em < now() - interval '3 minutes'
                       -- junta com as irmãs (mesma lancha e data) mesmo se alguma for mais nova
                     order by x.em limit 20 for update skip locked)
    returning l.*
  ),
  grp as (select p.lancha, p.data, array_agg(p.id order by p.id) ids from pegar p group by p.lancha, p.data)
  select g.ids, g.lancha, coalesce(la.nome, g.lancha), la.dados->>'pes',
         nullif(la.dados->>'capacidade','')::int, g.data,
         coalesce((select jsonb_agg(jsonb_build_object('horario', h, 'hora_ini', j.hora_ini, 'hora_fim', j.hora_fim,
                                                       'valor', public.preco_tabela(g.lancha, g.data, h)) order by o)
                     from unnest(array['manha','tarde','dia']) with ordinality u(h, o)
                     cross join lateral public.janela_livre(g.lancha, g.data, h) j
                    where j.livre), '[]'::jsonb)
    from grp g
    left join public.lanchas la on la.slug = g.lancha and la.ativa and not coalesce(la.oculta, false);
end $function$;
revoke execute on function public.liberacao_fila() from public, anon;
grant execute on function public.liberacao_fila() to authenticated, service_role;

create or replace function public.liberacao_marcar(p_ids bigint[], p_status text, p_resultado text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if not public._liberacao_pode() then raise exception 'sem permissão' using errcode = '42501'; end if;
  if p_status not in ('tratada','erro') then raise exception 'status inválido' using errcode = '22023'; end if;
  update public.lanchas_liberadas set status = p_status, resultado = left(p_resultado, 2000), tratada_em = now()
   where id = any(p_ids) and status = 'tratando';
end $function$;
revoke execute on function public.liberacao_marcar(bigint[], text, text) from public, anon;
grant execute on function public.liberacao_marcar(bigint[], text, text) to authenticated, service_role;

-- 3) candidatos --------------------------------------------------------------------------------------------------------
create or replace function public.liberacao_candidatos(p_lancha text, p_data date)
 returns table(tel text, nome text, cotado_em timestamptz, lanchas_cotadas text[], horarios_cotados text[], valor_min numeric)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
#variable_conflict use_column
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not public._liberacao_pode() then raise exception 'sem permissão' using errcode = '42501'; end if;
  return query
  with q as (
    select c.tel, max(c.criado_em) ult, array_agg(distinct c.lancha) ls, array_agg(distinct c.horario) hs, min(c.valor) vmin
      from public.cotacoes_garantidas c
     where c.data = p_data and c.criado_em > now() - interval '30 days'
     group by c.tel)
  select q.tel,
         (select k.nome from public.consultas k
           where right(regexp_replace(coalesce(k.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10) and coalesce(btrim(k.nome),'') <> ''
           order by k.criado_em desc limit 1),
         q.ult, q.ls, q.hs, q.vmin
    from q
   where q.tel ~ '^\d{10,16}$'
     -- fechou alguma coisa depois (reserva nova ou futura no mesmo telefone)
     and not exists (select 1 from public.anotacoes a join public.bloqueios b on b.id = a.bloqueio_id
                      where right(regexp_replace(coalesce(a.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10)
                        and (b.criado_em > q.ult - interval '1 day' or b.data >= hoje))
     -- consulta/pré-reserva lançada depois da última cotação (já está no fluxo de reserva)
     and not exists (select 1 from public.consultas k
                      where right(regexp_replace(coalesce(k.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10)
                        and k.criado_em > q.ult - interval '1 hour')
     -- já recebeu (ou foi pulado em definitivo) oferta de vaga liberada para essa data
     and not exists (select 1 from public.ofertas_liberacao o
                      where right(o.tel, 10) = right(q.tel, 10) and o.data = p_data
                        and (o.status = 'enviado' or (o.status = 'pulado' and coalesce(o.motivo,'') not like 'depois:%')))
   order by q.ult desc
   limit 100;
end $function$;
revoke execute on function public.liberacao_candidatos(text, date) from public, anon;
grant execute on function public.liberacao_candidatos(text, date) to authenticated, service_role;

-- 4) registro de cada envio/pulo -----------------------------------------------------------------------------------------
create or replace function public.liberacao_oferta_marcar(p_liberacao bigint, p_tel text, p_lancha text, p_data date,
                                                          p_status text, p_motivo text, p_texto text)
 returns bigint
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare nid bigint; t text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g');
begin
  if not public._liberacao_pode() then raise exception 'sem permissão' using errcode = '42501'; end if;
  if p_status not in ('enviado','pulado','erro') then raise exception 'status inválido' using errcode = '22023'; end if;
  insert into public.ofertas_liberacao (liberacao_id, tel, lancha, data, status, motivo, texto)
  values (p_liberacao, t, p_lancha, p_data, p_status, left(p_motivo, 300), left(p_texto, 2000))
  on conflict do nothing
  returning id into nid;
  return nid;  -- null = já havia oferta enviada para esse cliente e data
end $function$;
revoke execute on function public.liberacao_oferta_marcar(bigint, text, text, date, text, text, text) from public, anon;
grant execute on function public.liberacao_oferta_marcar(bigint, text, text, date, text, text, text) to authenticated, service_role;

-- leitura para o painel / conferência (últimos 7 dias) --------------------------------------------------------------------
create or replace function public.ofertas_liberacao_feitas()
 returns setof public.ofertas_liberacao
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select * from public.ofertas_liberacao
   where public._liberacao_pode() and criado_em > now() - interval '7 days'
   order by criado_em desc limit 200;
$function$;
revoke execute on function public.ofertas_liberacao_feitas() from public, anon;
grant execute on function public.ofertas_liberacao_feitas() to authenticated, service_role;

-- ofertas da Menino da Ilha para 30/12/2026 mandadas à mão em 29/12 às 11:19 (ordem do Rodrigo): não repetir
insert into public.ofertas_liberacao (tel, lancha, data, status, motivo, criado_em)
select t, 'menino-da-ilha', date '2026-12-30', 'enviado', 'manual 29/12 (ordem do Rodrigo)', timestamptz '2026-12-29 14:19:00+00'
  from unnest(array['5519992348786','5521998861995','556282832000','5492215993382','5491162542925','5511972112252','5512991677268']) t
 where not exists (select 1 from public.ofertas_liberacao o where right(o.tel,10) = right(t,10) and o.data = date '2026-12-30' and o.status = 'enviado');
