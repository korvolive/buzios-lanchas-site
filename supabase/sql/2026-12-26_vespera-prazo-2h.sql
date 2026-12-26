-- publicar: auto
-- 26/12/2026 (Rodrigo: "Pode colocar 2"): pré-reserva para passeio no DIA SEGUINTE (véspera) passa a durar 2 horas a partir
-- do lançamento (antes: até 23h59 do dia do lançamento, mínimo 2 h). Lançada de madrugada não vence antes das 8h.
-- Se as 2 h passarem das 23h, o prazo vai para as 8h do dia do passeio (regra noturna de 21/12). Aviso "vencendo" 1 h antes
-- (VPS aviso-1h-prazo) continua. Mesmo dia, 2+ dias, prazo curto de relançamento e grupo: sem mudança.
-- Só para pré-reservas criadas a partir do corte (prazo já combinado não muda).
-- _prazo_pre (segura_h que o dono vê) passa a dizer 2 h na véspera também.
-- Mesma regra em login/index.html (holdEnd/holdHrs), notificar (prazoFim) e VPS painel-worker/lib/prazo-pre.mjs. Idempotente.
create or replace function public._prazo_pre_fim(criado timestamp with time zone, d date)
 returns timestamp with time zone
 language sql
 stable
 set search_path to 'public'
as $function$
  with x as (
    select (criado at time zone 'America/Sao_Paulo') as ini_local,
           d - (criado at time zone 'America/Sao_Paulo')::date as dias,
           criado >= timestamptz '2026-12-08 21:00:00+00' as novo
  ), h as (
    select ini_local, dias, novo,
           case when dias >= 7 and not novo then interval '12 hours'
                when dias >= 2 then interval '6 hours'
                when dias = 1 then
                  case when public._epoca(d) in ('baixa', 'media') and public._feriadao(d, '{}'::text[]) is null
                       then interval '3 hours' else interval '2 hours' end
                else interval '1 hour' end as dur
    from x
  ), f as (select ini_local, dias, novo, ini_local + dur as fim_local from h),
  v as (
    select ini_local, dias, novo, fim_local,
           -- véspera (Rodrigo 2026-12-11, caso Thais/Les Zuzu): vence no mesmo dia em que foi lançada, com pelo menos 2 h.
           -- Lançada de madrugada não vence antes das 8h.
           greatest(least(case when extract(hour from fim_local) < 8 and fim_local::date = ini_local::date
                               then date_trunc('day', fim_local) + interval '8 hours' else fim_local end,
                          date_trunc('day', ini_local) + interval '23 hours 59 minutes'),
                    ini_local + interval '2 hours') as vesp
    from f
  )
  select (case
            -- véspera 2 h (Rodrigo 2026-12-26: "pode colocar 2"): pré-reserva criada a partir do corte para passeio no dia seguinte
            -- vence 2 h depois do lançamento. Lançada de madrugada não vence antes das 8h. Se as 2 h passarem das 23h,
            -- vai para as 8h do dia do passeio (regra noturna de 21/12).
            when dias = 1 and criado >= timestamptz '2026-12-26 18:00:00+00'
                 and greatest(ini_local + interval '2 hours', date_trunc('day', ini_local) + interval '8 hours')
                     >= date_trunc('day', ini_local) + interval '23 hours'
              then date_trunc('day', ini_local) + interval '1 day 8 hours'
            when dias = 1 and criado >= timestamptz '2026-12-26 18:00:00+00'
              then greatest(ini_local + interval '2 hours', date_trunc('day', ini_local) + interval '8 hours')
            -- 6 h (Rodrigo 2026-12-08): cairia entre 23h e 10h -> 22h do mesmo dia, se sobrarem 3 h; senão 10h do dia seguinte (regra de baixo)
            when dias >= 2 and novo and fim_local >= date_trunc('day', ini_local) + interval '23 hours'
                 and date_trunc('day', ini_local) + interval '22 hours' >= ini_local + interval '3 hours'
              then date_trunc('day', ini_local) + interval '22 hours'
            -- 7+ dias entre 08/12 14h e o corte (PR #1458): madrugada vira 22h do mesmo dia, se sobrarem 4 h
            when dias >= 7 and not novo and criado >= timestamptz '2026-12-08 17:00:00+00'
                 and (extract(hour from fim_local) >= 23 or extract(hour from fim_local) < 10)
                 and date_trunc('day', ini_local) + interval '22 hours' >= ini_local + interval '4 hours'
              then date_trunc('day', ini_local) + interval '22 hours'
            -- 2+ dias: nunca entre 23h e 10h (Rodrigo 2026-12-10; antes 9h)
            when dias >= 2 and extract(hour from fim_local) >= 23 then date_trunc('day', fim_local) + interval '1 day 10 hours'
            when dias >= 2 and extract(hour from fim_local) < 10 then date_trunc('day', fim_local) + interval '10 hours'
            -- véspera lançada tarde da noite (Rodrigo 2026-12-21): prazo às 23h ou depois vai para as 8h do dia do passeio
            when dias = 1 and criado >= timestamptz '2026-12-11 00:00:00+00'
                 and vesp >= date_trunc('day', ini_local) + interval '23 hours'
              then date_trunc('day', ini_local) + interval '1 day 8 hours'
            when dias = 1 and criado >= timestamptz '2026-12-11 00:00:00+00' then vesp
            -- véspera antes de 11/12 (caso pedido 77, 2026-11-19): ia para as 8h do dia do passeio
            when dias = 1 and extract(hour from fim_local) >= 23 then date_trunc('day', fim_local) + interval '1 day 8 hours'
            when dias = 1 and extract(hour from fim_local) < 8 then date_trunc('day', fim_local) + interval '8 hours'
            else fim_local end) at time zone 'America/Sao_Paulo'
  from v
$function$;

create or replace function public._prazo_pre(d date)
 returns interval language sql stable set search_path to 'public'
as $$
  select case when d - (now() at time zone 'America/Sao_Paulo')::date >= 2 then interval '6 hours'
              when d - (now() at time zone 'America/Sao_Paulo')::date = 1 then
                case when now() >= timestamptz '2026-12-26 18:00:00+00' then interval '2 hours'
                     when public._epoca(d) in ('baixa', 'media') and public._feriadao(d, '{}'::text[]) is null
                     then interval '3 hours' else interval '2 hours' end
              else interval '1 hour' end
$$;
grant execute on function public._prazo_pre_fim(timestamptz, date) to service_role;
grant execute on function public._prazo_pre(date) to service_role;
