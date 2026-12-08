-- publicar: auto
-- Rodrigo 2026-12-08: no calendário do painel, pré-reserva sem sinal pago aparece em laranja listrado ("Aguardando sinal" + hora em que vence).
-- O funcionário/marinheiro lê o calendário por esta função e nem sempre vê os valores: por isso ela agora diz se o horário é pré-reserva
-- ('pre') e até quando ('pre_ate': pagar_ate do pedido, senão o prazo padrão _prazo_pre_fim). Não mostra valor nenhum. Resto igual ao
-- 2026-12-02_marinheiro-valor-so-proximos.sql. Idempotente.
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
                     else 'sinal' end),
      'pre', pr.pre,
      'pre_ate', case when pr.pre then coalesce((select p.pagar_ate from public.pedidos p where p.bloqueio_id = b.id and p.status = 'pendente' and p.pagar_ate is not null order by p.id desc limit 1),
                                                public._prazo_pre_fim(b.criado_em, b.data)) end) end
  from public.bloqueios b
  join public.visualizadores v on v.lancha = b.lancha and v.user_id = auth.uid()
  left join lateral (select true as fixo from public.marinheiros m where m.user_id = auth.uid() and m.lancha = b.lancha and m.fixo limit 1) fx on true
  left join public.anotacoes a on a.bloqueio_id = b.id
  cross join (select (now() at time zone 'America/Sao_Paulo')::date as d) hoje
  cross join lateral (select (a.bloqueio_id is not null and coalesce(a.valor,0) > 0 and a.sinal = 0 and a.origem is distinct from 'fora'
                              and b.status_manual is null and b.revenda is null and b.data >= hoje.d) as pre) pr
  where b.lancha = l and (de is null or b.data >= de) and (ate is null or b.data <= ate)
  order by b.data, b.horario
  limit 400;
$function$;
