-- publicar: auto
-- 23/12/2026 (Rodrigo): "resgatar os clientes que tiveram interesse em datas que seguem disponíveis".
-- Caso que motivou: cliente +1 619 recebeu do Lucas o preço da Miss Bardot para 23/12 à tarde, sumiu antes de mandar
-- nome e e-mail, e o Rodrigo mandou à mão: "Ainda tem interesse? Está livre para hoje, consigo um desconto de última hora".
-- Rodrigo: só para quem tem interesse de verdade; quem fechou outra lancha ou mostrou desinteresse não recebe.
--
-- Como funciona:
--  1) resgate_interessados(): lista para o painel (só administrador) quem recebeu cotação (cotacoes_garantidas, gravada
--     pela ponte a cada preço que o Lucas passa) de uma lancha numa data que CONTINUA LIVRE, sem ter fechado nada depois:
--     sem reserva (anotacoes) nova ou futura com o mesmo telefone, sem consulta/pré-reserva lançada depois da cotação,
--     sem resgate já feito (ou pulado por desinteresse) para o mesmo cliente e data. Uma linha por cliente e data (Miss Bardot primeiro, senão a
--     cotação mais recente). Hoje só se a saída ainda está a 2 horas ou mais.
--     Miss Bardot hoje ou amanhã leva a marca do desconto de última hora (regra mb_em_cima_da_hora: 10%, até 15% se o
--     cliente pedir; a VPS confere de novo, com feriados/Réveillon/Carnaval).
--  2) resgate_pedir(): o botão "Mandar" do painel grava o pedido de envio (status 'pedido'). Não manda nada daqui.
--  3) A VPS (painel-worker, sessão de operador) pega os pedidos, lê a conversa e PULA quem recusou, se despediu, disse que
--     fechou com outro, está conversando agora ou está em atendimento manual; se estiver tudo certo, manda pelo número
--     oficial e marca 'enviado' (resgate_marcar). 1 vez por cliente e data, nunca de novo.
-- Idempotente.

create table if not exists public.resgates_interesse (
  id bigserial primary key,
  criado_em timestamptz not null default now(),
  criado_por uuid default auth.uid(),
  tel text not null check (tel ~ '^\d{10,16}$'),
  lancha text not null,
  data date not null,
  horario text not null,
  hora_ini text,
  hora_fim text,
  valor_cotado numeric,
  desconto boolean not null default false,
  nome text,
  status text not null default 'pedido' check (status in ('pedido','enviando','enviado','pulado','erro')),
  motivo text,
  texto text,
  tratado_em timestamptz
);
create unique index if not exists resgates_interesse_um on public.resgates_interesse (right(tel, 10), data)
  where status in ('pedido','enviando','enviado');
create index if not exists resgates_interesse_status on public.resgates_interesse (status, criado_em);
alter table public.resgates_interesse enable row level security;
revoke all on public.resgates_interesse from public, anon, authenticated;

-- lista para o painel ------------------------------------------------------------------------------------------
create or replace function public._resgate_candidatos()
 returns table(tel text, nome text, lancha text, data date, horario text, hora_ini text, hora_fim text, valor numeric,
               desconto boolean, cotado_em timestamptz, outras text[])
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with agora as (select (now() at time zone 'America/Sao_Paulo') t),
  hoje as (select t::date d, t from agora),
  q as (  -- última cotação de cada cliente + lancha + data + horário, nos últimos 30 dias, para hoje até 60 dias
    select distinct on (c.tel, c.lancha, c.data, c.horario) c.tel, c.lancha, c.data, c.horario, c.hora_ini, c.hora_fim,
           c.valor, c.criado_em
      from public.cotacoes_garantidas c, hoje
     where c.data between hoje.d and hoje.d + 60
       and c.criado_em > now() - interval '30 days'
       and c.criado_em < now() - interval '3 hours'          -- deixa o Lucas conversar antes
       and c.horario in ('manha','tarde','dia')
     order by c.tel, c.lancha, c.data, c.horario, (c.hora_ini is null) desc, c.criado_em desc),
  ult as (select tel, max(criado_em) ult from q group by tel),
  f as (
    select q.*, j.livre, j.hora_ini j_ini, j.hora_fim j_fim
      from q
      join ult u on u.tel = q.tel
      cross join lateral public.janela_livre(q.lancha, q.data, q.horario) j
     where j.livre
       -- fechou alguma coisa depois (reserva nova ou futura no mesmo telefone)
       and not exists (select 1 from public.anotacoes a join public.bloqueios b on b.id = a.bloqueio_id
                        where right(regexp_replace(coalesce(a.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10)
                          and (b.criado_em > u.ult - interval '1 day' or b.data >= (select d from hoje)))
       -- consulta/pré-reserva lançada depois da última cotação (o Lucas já está no fluxo de reserva)
       and not exists (select 1 from public.consultas k
                        where right(regexp_replace(coalesce(k.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10)
                          and k.criado_em > u.ult - interval '1 hour')
       -- resgate já feito, na fila ou pulado para esse cliente e data (pulado só volta se a VPS marcou 'depois:',
       -- ex.: cliente conversando agora ou atendimento manual)
       and not exists (select 1 from public.resgates_interesse r
                        where right(r.tel, 10) = right(q.tel, 10) and r.data = q.data
                          and not (r.status = 'pulado' and r.motivo like 'depois:%'))
       -- hoje: a saída ainda tem que estar a 2 horas ou mais
       and (q.data > (select d from hoje)
            or to_timestamp((select d from hoje)::text || ' ' || coalesce(q.hora_ini, j.hora_ini), 'YYYY-MM-DD HH24:MI')::timestamp
               >= (select t from hoje) + interval '2 hours')
  ),
  esc as (  -- uma linha por cliente e data: Miss Bardot primeiro, depois a cotação mais recente
    select distinct on (f.tel, f.data) f.*,
           array(select distinct boat from (select f2.lancha boat from f f2 where f2.tel = f.tel and f2.data = f.data and f2.lancha <> f.lancha) s) outras
      from f
     order by f.tel, f.data, (f.lancha = 'miss-bardot') desc, f.criado_em desc, (f.horario = 'dia')
  )
  select e.tel,
         (select k.nome from public.consultas k
           where right(regexp_replace(coalesce(k.telefone,''), '\D', '', 'g'), 10) = right(e.tel, 10) and coalesce(btrim(k.nome),'') <> ''
           order by k.criado_em desc limit 1),
         e.lancha, e.data, e.horario, coalesce(e.hora_ini, e.j_ini), coalesce(e.hora_fim, e.j_fim), e.valor,
         (e.lancha = 'miss-bardot' and e.data <= (select d + 1 from hoje)),
         e.criado_em, e.outras
    from esc e
   order by e.data, e.criado_em desc
   limit 300;
$function$;
revoke execute on function public._resgate_candidatos() from public, anon, authenticated;
grant execute on function public._resgate_candidatos() to service_role;

create or replace function public.resgate_interessados()
 returns table(tel text, nome text, lancha text, data date, horario text, hora_ini text, hora_fim text, valor numeric,
               desconto boolean, cotado_em timestamptz, outras text[])
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select * from public._resgate_candidatos() where public.e_admin();
$function$;
revoke execute on function public.resgate_interessados() from public, anon;
grant execute on function public.resgate_interessados() to authenticated, service_role;

-- histórico curto para o painel (o que foi mandado ou pulado e por quê) ------------------------------------------
create or replace function public.resgates_feitos()
 returns setof public.resgates_interesse
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select * from public.resgates_interesse
   where public.e_admin() and criado_em > now() - interval '7 days'
   order by criado_em desc limit 100;
$function$;
revoke execute on function public.resgates_feitos() from public, anon;
grant execute on function public.resgates_feitos() to authenticated, service_role;

-- botão "Mandar" do painel: grava o pedido (a VPS envia) -----------------------------------------------------------
create or replace function public.resgate_pedir(p_tel text, p_data date)
 returns bigint
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare c record; nid bigint; t text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g');
begin
  if not public.e_admin() then raise exception 'sem permissão' using errcode = '42501'; end if;
  select * into c from public._resgate_candidatos() x where x.tel = t and x.data = p_data limit 1;
  if not found then raise exception 'Esse cliente não está mais na lista (data ocupada, já fechou ou já foi resgatado).' using errcode = 'P0001'; end if;
  insert into public.resgates_interesse (tel, lancha, data, horario, hora_ini, hora_fim, valor_cotado, desconto, nome)
  values (c.tel, c.lancha, c.data, c.horario, c.hora_ini, c.hora_fim, c.valor, c.desconto, c.nome)
  on conflict do nothing
  returning id into nid;
  if nid is null then raise exception 'Esse cliente já está na fila de resgate.' using errcode = 'P0001'; end if;
  return nid;
end $function$;
revoke execute on function public.resgate_pedir(text, date) from public, anon;
grant execute on function public.resgate_pedir(text, date) to authenticated, service_role;

-- VPS: fila e resultado ----------------------------------------------------------------------------------------------
create or replace function public.resgate_fila()
 returns setof public.resgates_interesse
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or auth.role() = 'service_role') then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  -- 'enviando' parado há mais de 15 min volta a ser erro (a VPS caiu no meio): nunca reenvia sozinho
  update public.resgates_interesse set status = 'erro', motivo = 'envio interrompido', tratado_em = now()
   where status = 'enviando' and tratado_em < now() - interval '15 minutes';
  return query
  update public.resgates_interesse r set status = 'enviando', tratado_em = now()
   where r.id in (select id from public.resgates_interesse where status = 'pedido' order by criado_em limit 5 for update skip locked)
  returning r.*;
end $function$;
revoke execute on function public.resgate_fila() from public, anon;
grant execute on function public.resgate_fila() to authenticated, service_role;

create or replace function public.resgate_marcar(p_id bigint, p_status text, p_motivo text, p_texto text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or auth.role() = 'service_role') then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  if p_status not in ('enviado','pulado','erro') then raise exception 'status inválido' using errcode = '22023'; end if;
  update public.resgates_interesse
     set status = p_status, motivo = left(p_motivo, 300), texto = left(p_texto, 2000), tratado_em = now()
   where id = p_id and status = 'enviando';
end $function$;
revoke execute on function public.resgate_marcar(bigint, text, text, text) from public, anon;
grant execute on function public.resgate_marcar(bigint, text, text, text) to authenticated, service_role;
