-- publicar: auto
-- Búzios Lanchas, 2026-11-29 (Rodrigo escolheu os itens 1 e 2 do diagnóstico de 29/11):
-- 1) As consultas do site não somem mais: quando a data passa, a consulta vai para consultas_arquivo (com o desfecho) antes de sair
--    da lista. A lista do painel continua igual (a consulta ainda sai de lá na mesma hora de antes).
--    A "resposta" que a limpeza presume depois de 24 h continua (é ela que tira a consulta da lista), mas agora fica marcada como
--    presumida (wa_resposta_presumida) e não conta como atendimento de verdade em nenhum relatório.
--    Desfecho de cada cliente, pelo que o banco sabe de verdade: pagou > pre_reserva > cotou > conversou (o Lucas tem a conversa na
--    memória depois da consulta) > recusada (pelo admin) > sem_conversa.
-- 2) Funil de vendas por dia para a aba Lucro (funil_vendas): gasto do Google, cliques no WhatsApp, conversas novas, consultas,
--    cotações, pedidos, reservas pagas e custo por venda. E o clique no WhatsApp do site fica ligado ao número que chamou logo
--    depois (rastreio_visitas.wa_tel8), para a venda fechada no WhatsApp contar como vinda do anúncio (metricas_marketing e a
--    conversão que vai ao Google Analytics/Meta).
-- Nada aqui trava atendimento, reserva ou pagamento: o gatilho novo engole qualquer erro. Idempotente.

-- ---------- 1. consultas: resposta presumida marcada e arquivo ----------
alter table public.consultas add column if not exists wa_resposta_presumida boolean not null default false;
update public.consultas set wa_resposta_presumida = true
 where not wa_resposta_presumida and wa_resposta_em is not null and wa_resposta_em = criado_em + interval '24 hours';

create table if not exists public.consultas_arquivo (
  id bigint primary key,            -- o mesmo id da consulta
  criado_em timestamptz,
  telefone text,
  lancha text,
  data date,
  origem text,
  lang text,
  criado_por uuid,
  recusa_auto boolean,
  wa_resposta_presumida boolean,
  desfecho text not null,
  arquivada_em timestamptz not null default now(),
  dados jsonb not null              -- a linha inteira, como estava
);
create index if not exists consultas_arquivo_criado on public.consultas_arquivo (criado_em);
alter table public.consultas_arquivo enable row level security;
revoke all on public.consultas_arquivo from anon, authenticated;
grant select on public.consultas_arquivo to authenticated;
drop policy if exists consultas_arquivo_admin_le on public.consultas_arquivo;
create policy consultas_arquivo_admin_le on public.consultas_arquivo for select to authenticated using (public.e_admin());

-- LGPD: a consulta arquivada (tem telefone) fica 400 dias, como o funil do vendedor, e depois sai sozinha
do $$ begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    perform cron.unschedule('consultas-arquivo-limpar') where exists (select 1 from cron.job where jobname = 'consultas-arquivo-limpar');
    perform cron.schedule('consultas-arquivo-limpar', '37 4 * * *', $c$delete from public.consultas_arquivo where arquivada_em < now() - interval '400 days'$c$);
  end if;
end $$;

-- últimos 8 dígitos (mesma regra do resto do banco); null quando não é um número
create or replace function public._tel8(p text) returns text language sql immutable set search_path = public as $$
  select case when p is null or p ~* '@lid' then null
              when length(regexp_replace(p, '\D', '', 'g')) >= 8 then right(regexp_replace(p, '\D', '', 'g'), 8) end
$$;

-- o que aconteceu com quem fez a consulta (só fatos gravados no banco)
create or replace function public._consulta_desfecho(p_tel text, p_desde timestamptz, p_recusa_auto boolean default true)
returns text language plpgsql stable security definer set search_path = public as $$
declare t text := public._tel8(p_tel); d timestamptz := p_desde - interval '1 day';
begin
  if t is null then return 'sem_telefone'; end if;
  if exists (select 1 from pedidos p join clientes cl on cl.user_id = p.cliente
              where public._tel8(cl.whatsapp) = t and p.criado_em >= d and coalesce(p.motivo, '') not like 'TESTE%'
                and (p.comprovante_em is not null
                     or exists (select 1 from pagamentos_asaas a where a.pedido = p.id and a.pago_em is not null)
                     or exists (select 1 from pagamentos_pp pp where pp.pedido = p.id and pp.pago_em is not null and pp.captura is not null)))
     or exists (select 1 from anotacoes a join bloqueios b on b.id = a.bloqueio_id
                 where public._tel8(a.telefone) = t and b.criado_em >= d
                   and (b.status_manual in ('sinal', 'confirmada', 'pago', 'finalizado') or a.comprovante is not null)) then
    return 'pagou';
  end if;
  if exists (select 1 from pedidos p join clientes cl on cl.user_id = p.cliente
              where public._tel8(cl.whatsapp) = t and p.criado_em >= d and coalesce(p.motivo, '') not like 'TESTE%')
     or exists (select 1 from anotacoes a join bloqueios b on b.id = a.bloqueio_id where public._tel8(a.telefone) = t and b.criado_em >= d) then
    return 'pre_reserva';
  end if;
  if exists (select 1 from cotacoes_garantidas g where public._tel8(g.tel) = t and g.criado_em >= d) then return 'cotou'; end if;
  if exists (select 1 from memoria_clientes m where public._tel8(m.chat) = t and m.visto_ate >= extract(epoch from p_desde)) then return 'conversou'; end if;
  if p_recusa_auto is false then return 'recusada'; end if;
  return 'sem_conversa';
end $$;
revoke all on function public._consulta_desfecho(text, timestamptz, boolean) from public, anon, authenticated;

-- limpeza de 15 em 15 min: o mesmo de antes, mas a resposta presumida fica marcada e a consulta vai para o arquivo antes de sair
create or replace function public.consultas_limpeza()
returns void language plpgsql security definer set search_path to 'public' as $$
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  -- mais de 24h sem marca = já atendida pelo Lucas no WhatsApp (presumido: só tira da lista, não conta como atendimento)
  update public.consultas set wa_resposta_em = criado_em + interval '24 hours', wa_resposta_presumida = true
   where recusada_em is null and wa_resposta_em is null and chamou
     and criado_em < now() - interval '24 hours';
  update public.consultas set recusada_em = now(), recusa_auto = true
   where recusada_em is null and data >= hoje and wa_resposta_em is not null
     and greatest(wa_resposta_em, coalesce(respondeu_em, wa_resposta_em)) < now() - interval '48 hours';
  -- data do passeio já passou: sai da lista sozinha
  update public.consultas set recusada_em = now(), recusa_auto = true
   where recusada_em is null and data < hoje;
  -- arquiva (com o desfecho) e só então tira da tabela da lista
  insert into public.consultas_arquivo (id, criado_em, telefone, lancha, data, origem, lang, criado_por, recusa_auto, wa_resposta_presumida, desfecho, dados)
  select c.id, c.criado_em, c.telefone, c.lancha, c.data, c.origem, c.lang, c.criado_por, c.recusa_auto, c.wa_resposta_presumida,
         public._consulta_desfecho(c.telefone, c.criado_em, c.recusa_auto), to_jsonb(c)
    from public.consultas c
   where c.recusada_em is not null and c.data < hoje
  on conflict (id) do nothing;
  delete from public.consultas c
   where c.recusada_em is not null and c.data < hoje
     and exists (select 1 from public.consultas_arquivo a where a.id = c.id);
end $$;
revoke all on function public.consultas_limpeza() from public, anon, authenticated;

-- ---------- 2a. clique no WhatsApp do site ligado ao número que chamou ----------
alter table public.rastreio_visitas add column if not exists wa_tel8 text;
create index if not exists rastreio_visitas_wa_tel8 on public.rastreio_visitas (wa_tel8) where wa_tel8 is not null;

-- liga o clique mais recente ainda sem dono (10 min antes até 30 s depois, mesmo site) ao número novo que o vigia marcou
create or replace function public._ligar_clique_whatsapp(p_tel text, p_origem text, p_em timestamptz)
returns void language plpgsql security definer set search_path = public as $$
declare t text := public._tel8(p_tel);
begin
  if t is null then return; end if;
  if exists (select 1 from rastreio_visitas where wa_tel8 = t and criado_em > p_em - interval '30 days') then return; end if;
  update rastreio_visitas set wa_tel8 = t
   where id = (select v.id from rastreio_visitas v
                where v.evento = 'whatsapp_click' and v.wa_tel8 is null
                  and v.criado_em between p_em - interval '10 minutes' and p_em + interval '30 seconds'
                  and (coalesce(v.site, '') like '%bordazul%') = (p_origem = 'bordazul')
                order by abs(extract(epoch from p_em - v.criado_em)) limit 1);
end $$;
revoke all on function public._ligar_clique_whatsapp(text, text, timestamptz) from public, anon, authenticated;

create or replace function public.tg_origem_liga_clique()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin
    -- número novo, ou que voltou depois de 30 dias (marcar_origem só atualiza a hora nas outras mensagens)
    if tg_op = 'INSERT' or old.atualizado_em < now() - interval '30 days' then
      perform public._ligar_clique_whatsapp(new.tel, new.origem, now());
    end if;
  exception when others then null; -- nunca atrapalha o vigia
  end;
  return null;
end $$;
revoke all on function public.tg_origem_liga_clique() from public, anon, authenticated;
drop trigger if exists zz_origem_liga_clique on public.atendimento_origem;
create trigger zz_origem_liga_clique after insert or update of atualizado_em on public.atendimento_origem
  for each row execute function public.tg_origem_liga_clique();

-- uma vez: os contatos já registrados, em ordem
do $$ declare o record; begin
  for o in select tel, origem, criado_em from public.atendimento_origem order by criado_em loop
    perform public._ligar_clique_whatsapp(o.tel, o.origem, o.criado_em);
  end loop;
end $$;

-- ---------- 2b. a reserva veio do anúncio do Google? ----------
-- visita com marca do Google ligada ao pedido: pela página /pagar, pela conta, pela consulta do mesmo WhatsApp ou pelo clique no
-- WhatsApp do site ligado ao número (até 30 dias antes do pedido)
create or replace function public._pedido_google(p_pedido bigint)
returns boolean language sql stable security definer set search_path = public as $$
  with p as (select p.id, p.cliente, p.criado_em, public._tel8(cl.whatsapp) t
               from pedidos p left join clientes cl on cl.user_id = p.cliente where p.id = p_pedido)
  select exists (
    select 1 from rastreio_visitas v, p
     where (v.gclid is not null or v.gbraid is not null or v.wbraid is not null or lower(coalesce(v.utm_source, '')) = 'google')
       and v.criado_em between p.criado_em - interval '30 days' and p.criado_em + interval '1 day'
       and (v.pedido = p.id
            or (p.cliente is not null and v.usuario = p.cliente)
            or (p.t is not null and v.wa_tel8 = p.t)
            or (p.t is not null and v.consulta in (
                  select c.chave from consultas c where public._tel8(c.telefone) = p.t
                  union all
                  select (a.dados->>'chave')::uuid from consultas_arquivo a where public._tel8(a.telefone) = p.t and a.dados ? 'chave'))))
$$;
revoke all on function public._pedido_google(bigint) from public, anon, authenticated;

-- metricas_marketing (lida pelo Diretor): igual a antes, só a "reserva paga vinda do Google" passa a usar _pedido_google
create or replace function public.metricas_marketing(p_de date, p_ate date)
 returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare r jsonb;
begin
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 92 then raise exception 'periodo'; end if;
  with dias as (
    select d::date dia from generate_series(p_de, p_ate, interval '1 day') d
  ), vis as (
    select (v.criado_em at time zone 'America/Sao_Paulo')::date dia, v.evento, v.pagina, v.pedido,
           coalesce(nullif(lower(v.utm_campaign), ''), '') camp,
           (v.gclid is not null or v.gbraid is not null or v.wbraid is not null or lower(coalesce(v.utm_source, '')) = 'google') google
    from rastreio_visitas v
    where v.criado_em >= (p_de::timestamp at time zone 'America/Sao_Paulo')
      and v.criado_em < ((p_ate + 1)::timestamp at time zone 'America/Sao_Paulo')
  ), cliques as (
    select dia,
      count(*) total,
      count(*) filter (where google) google,
      count(*) filter (where pagina like '/es%') site_es,
      count(*) filter (where pagina like '/en%') site_en,
      count(*) filter (where pagina not like '/es%' and pagina not like '/en%') site_pt,
      count(*) filter (where google and pagina like '/es%') google_es,
      count(*) filter (where google and pagina like '/en%') google_en
    from vis where evento = 'whatsapp_click' group by dia
  ), camp_cliques as (
    select dia, jsonb_object_agg(camp, n) j from (
      select dia, camp, count(*) n from vis where evento = 'whatsapp_click' and camp <> '' group by dia, camp) x group by dia
  ), leads as (
    select dia, count(*) total, count(*) filter (where google) google from vis where evento = 'lead' group by dia
  ), ped as (
    select (p.criado_em at time zone 'America/Sao_Paulo')::date dia,
      count(*) criados, count(*) filter (where p.status = 'cancelado') cancelados
    from pedidos p
    where p.criado_em >= (p_de::timestamp at time zone 'America/Sao_Paulo')
      and p.criado_em < ((p_ate + 1)::timestamp at time zone 'America/Sao_Paulo')
    group by 1
  ), pago as (
    select c.pedido, (c.pago_em at time zone 'America/Sao_Paulo')::date dia, c.valor,
      public._pedido_google(c.pedido) google,
      (select lower(v.utm_campaign) from rastreio_visitas v where v.pedido = c.pedido and coalesce(v.utm_campaign, '') <> ''
       order by v.criado_em desc limit 1) camp
    from conversoes c
    where c.evento = 'purchase'
      and c.pago_em >= (p_de::timestamp at time zone 'America/Sao_Paulo')
      and c.pago_em < ((p_ate + 1)::timestamp at time zone 'America/Sao_Paulo')
  ), pagos as (
    select dia, count(*) n, sum(valor) sinal, count(*) filter (where google) google, coalesce(sum(valor) filter (where google), 0) sinal_google
    from pago group by dia
  ), camp_pagos as (
    select dia, jsonb_object_agg(camp, n) j from (select dia, camp, count(*) n from pago where camp is not null group by dia, camp) x group by dia
  ), gasto as (
    select data dia, sum(valor) valor from lucro_gastos where nome = 'Google Ads' and data between p_de and p_ate group by data
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'dia', d.dia,
      'gasto_google_ads', g.valor,
      'cliques_whatsapp_site', coalesce(c.total, 0),
      'cliques_whatsapp_site_vindos_do_google', coalesce(c.google, 0),
      'cliques_whatsapp_por_idioma', jsonb_build_object('pt', coalesce(c.site_pt, 0), 'es', coalesce(c.site_es, 0), 'en', coalesce(c.site_en, 0)),
      'cliques_whatsapp_google_por_idioma', jsonb_build_object('es', coalesce(c.google_es, 0), 'en', coalesce(c.google_en, 0)),
      'cliques_whatsapp_por_campanha', coalesce(cc.j, '{}'::jsonb),
      'leads_site', coalesce(l.total, 0),
      'leads_site_vindos_do_google', coalesce(l.google, 0),
      'pedidos_criados', coalesce(pe.criados, 0),
      'pedidos_criados_ja_cancelados', coalesce(pe.cancelados, 0),
      'reservas_pagas', coalesce(pg.n, 0),
      'sinal_pago', coalesce(pg.sinal, 0),
      'reservas_pagas_vindas_do_google', coalesce(pg.google, 0),
      'sinal_pago_vindo_do_google', coalesce(pg.sinal_google, 0),
      'reservas_pagas_por_campanha', coalesce(cp.j, '{}'::jsonb),
      'custo_por_reserva_paga', case when coalesce(pg.n, 0) > 0 and g.valor is not null then round(g.valor / pg.n, 2) end,
      'custo_por_reserva_paga_do_google', case when coalesce(pg.google, 0) > 0 and g.valor is not null then round(g.valor / pg.google, 2) end
    ) order by d.dia), '[]'::jsonb)
  into r
  from dias d
  left join cliques c on c.dia = d.dia
  left join camp_cliques cc on cc.dia = d.dia
  left join leads l on l.dia = d.dia
  left join ped pe on pe.dia = d.dia
  left join pagos pg on pg.dia = d.dia
  left join camp_pagos cp on cp.dia = d.dia
  left join gasto g on g.dia = d.dia;
  return r;
end $function$;

-- ---------- 2c. funil de vendas da aba Lucro (só administrador) ----------
-- Reserva paga = primeiro pagamento confirmado do pedido (Asaas confirmado/recebido, PayPal capturado ou comprovante), sem os
-- pedidos de teste e sem os pagamentos de teste de R$ 5. Conta pela hora do pagamento.
create or replace function public.funil_vendas(p_de date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb; ini timestamptz; fim timestamptz;
begin
  if not public.e_admin() then raise exception 'Só o administrador'; end if;
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 366 then raise exception 'periodo'; end if;
  ini := p_de::timestamp at time zone 'America/Sao_Paulo';
  fim := (p_ate + 1)::timestamp at time zone 'America/Sao_Paulo';
  with
  gasto as (select coalesce(sum(valor), 0) v from lucro_gastos where nome = 'Google Ads' and data between p_de and p_ate),
  cliques as (select count(*) n, count(*) filter (where gclid is not null or gbraid is not null or wbraid is not null or lower(coalesce(utm_source, '')) = 'google') g
                from rastreio_visitas where evento = 'whatsapp_click' and criado_em >= ini and criado_em < fim),
  conversas as (select count(*) n,
                       count(*) filter (where exists (select 1 from rastreio_visitas v where v.wa_tel8 = public._tel8(o.tel))) site,
                       count(*) filter (where exists (select 1 from rastreio_visitas v where v.wa_tel8 = public._tel8(o.tel)
                                                       and (v.gclid is not null or v.gbraid is not null or v.wbraid is not null or lower(coalesce(v.utm_source, '')) = 'google'))) g
                  from atendimento_origem o where o.criado_em >= ini and o.criado_em < fim),
  cons as (
    select c.criado_em, public._consulta_desfecho(c.telefone, c.criado_em, c.recusada_em is null or c.recusa_auto) desfecho, c.wa_resposta_presumida pres
      from consultas c where c.criado_por is null and c.criado_em >= ini and c.criado_em < fim
    union all
    select a.criado_em, a.desfecho, coalesce(a.wa_resposta_presumida, false)
      from consultas_arquivo a where a.criado_por is null and a.criado_em >= ini and a.criado_em < fim),
  consd as (select coalesce(jsonb_object_agg(desfecho, n), '{}'::jsonb) j, coalesce(sum(n), 0) n, coalesce(sum(p), 0) p
              from (select desfecho, count(*) n, count(*) filter (where pres) p from cons group by desfecho) x),
  cot as (select count(distinct public._tel8(tel)) n from cotacoes_garantidas where criado_em >= ini and criado_em < fim and public._tel8(tel) is not null),
  ped as (select count(*) n from pedidos where criado_em >= ini and criado_em < fim and coalesce(motivo, '') not like 'TESTE%'),
  pg as (
    select x.pedido, min(x.em) em, max(x.valor) valor from (
      select a.pedido, a.pago_em em, coalesce(a.sinal, a.valor) valor from pagamentos_asaas a
       where a.pago_em is not null and a.status in ('CONFIRMED', 'RECEIVED', 'RECEIVED_IN_CASH')
      union all
      select pp.pedido, pp.pago_em, null from pagamentos_pp pp where pp.pago_em is not null and pp.captura is not null
      union all
      select p.id, p.comprovante_em, p.sinal_valor from pedidos p where p.comprovante_em is not null) x
    group by x.pedido),
  pagos as (
    select pg.pedido, pg.em, coalesce(pg.valor, p.sinal_valor, 0) valor, public._pedido_google(pg.pedido) g
      from pg join pedidos p on p.id = pg.pedido
     where pg.em >= ini and pg.em < fim and coalesce(p.motivo, '') not like 'TESTE%' and coalesce(pg.valor, p.sinal_valor, 0) > 5),
  pagos_t as (select count(*) n, count(*) filter (where g) g, coalesce(sum(valor), 0) v from pagos),
  dia as (
    select d::date dia from generate_series(p_de, p_ate, interval '1 day') d),
  por_dia as (
    select d.dia,
      (select coalesce(sum(valor), 0) from lucro_gastos where nome = 'Google Ads' and data = d.dia) gasto,
      (select count(*) from rastreio_visitas v where v.evento = 'whatsapp_click' and (v.criado_em at time zone 'America/Sao_Paulo')::date = d.dia) cliques,
      (select count(*) from atendimento_origem o where (o.criado_em at time zone 'America/Sao_Paulo')::date = d.dia) conversas,
      (select count(*) from cons where (cons.criado_em at time zone 'America/Sao_Paulo')::date = d.dia) consultas,
      (select count(distinct public._tel8(tel)) from cotacoes_garantidas g where (g.criado_em at time zone 'America/Sao_Paulo')::date = d.dia and public._tel8(tel) is not null) cotados,
      (select count(*) from pagos where (pagos.em at time zone 'America/Sao_Paulo')::date = d.dia) pagos,
      (select count(*) from pagos where g and (pagos.em at time zone 'America/Sao_Paulo')::date = d.dia) pagos_google
    from dia d)
  select jsonb_build_object(
    'de', p_de, 'ate', p_ate,
    'gasto_google', (select v from gasto),
    'cliques_whatsapp', (select n from cliques), 'cliques_whatsapp_google', (select g from cliques),
    'conversas_novas', (select n from conversas), 'conversas_do_site', (select site from conversas), 'conversas_do_google', (select g from conversas),
    'consultas_site', (select n from consd), 'consultas_resposta_presumida', (select p from consd), 'consultas_desfecho', (select j from consd),
    'cotados', (select n from cot),
    'pedidos', (select n from ped),
    'pagos', (select n from pagos_t), 'pagos_google', (select g from pagos_t), 'sinal_pago', (select v from pagos_t),
    'custo_por_venda', case when (select n from pagos_t) > 0 and (select v from gasto) > 0 then round((select v from gasto) / (select n from pagos_t), 2) end,
    'custo_por_venda_google', case when (select g from pagos_t) > 0 and (select v from gasto) > 0 then round((select v from gasto) / (select g from pagos_t), 2) end,
    'dias', (select coalesce(jsonb_agg(to_jsonb(por_dia) order by dia), '[]'::jsonb) from por_dia))
  into r;
  return r;
end $$;
revoke all on function public.funil_vendas(date, date) from public, anon;
grant execute on function public.funil_vendas(date, date) to authenticated;
