-- publicar: auto
-- Rodrigo 2026-12-02: marinheiro fixo (e funcionário) vê o valor e o sinal só dos passeios de hoje em diante (ele cobra o restante a bordo).
-- Passeio que já passou volta sem valor: sem histórico nem soma do mês, para não ficar sabendo quanto o dono ganha. O dono continua vendo tudo
-- (o dono não usa esta função: lê a tabela direto). Idempotente.
create or replace function public.passeios_visualizador(l text, de date, ate date)
 returns table(id bigint, lancha text, data date, horario text, anotacoes jsonb)
 language sql stable security definer
 set search_path to 'public'
as $function$
  select b.id, b.lancha, b.data, b.horario,
    case when a.bloqueio_id is null then null else jsonb_build_object('origem',a.origem,'cliente',a.cliente,'telefone',a.telefone,'pessoas',a.pessoas,
      'valor', case when (v.ver_valores or fx.fixo) and b.data >= hoje.d then a.valor end, 'sinal', case when (v.ver_valores or fx.fixo) and b.data >= hoje.d then a.sinal end, 'obs', a.obs, 'marinheiro', a.marinheiro,
      'embarque', a.embarque, 'ajudante', a.ajudante, 'hora_ini', a.hora_ini, 'hora_fim', a.hora_fim, 'obs_marinheiro', a.obs_marinheiro,
      'status', coalesce(b.status_manual,
                 case when exists (select 1 from public.realizados r where r.bloqueio_id = b.id and r.aconteceu) then 'finalizado'
                     when b.revenda is not null then 'revenda'
                     when coalesce(a.valor,0) > 0 and coalesce(a.sinal,0) >= a.valor then 'pago'
                     when coalesce(a.sinal,0) > 0 then 'confirmada'
                     else 'sinal' end)) end
  from public.bloqueios b
  join public.visualizadores v on v.lancha = b.lancha and v.user_id = auth.uid()
  left join lateral (select true as fixo from public.marinheiros m where m.user_id = auth.uid() and m.lancha = b.lancha and m.fixo limit 1) fx on true
  left join public.anotacoes a on a.bloqueio_id = b.id
  cross join (select (now() at time zone 'America/Sao_Paulo')::date as d) hoje
  where b.lancha = l and (de is null or b.data >= de) and (ate is null or b.data <= ate)
  order by b.data, b.horario
  limit 400;
$function$;
