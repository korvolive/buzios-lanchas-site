-- publicar: auto
-- Rodrigo 2026-12-08 ("vamos reduzir pra 6 horas... os clientes tão demorando muito a pagar e a lancha fica travada").
-- Pré-reserva de passeio a 2 dias ou mais: 6 h contadas do lançamento (antes: 12 h a 7+ dias). Nunca vence entre 23h e 9h (Brasília):
--   lançada 03:00-16:59 -> lançamento + 6 h (até 22:59, igual à regra de sempre; o prazo curto de relançamento depende disso);
--   lançada 17:00-19:00 -> 22h do mesmo dia (3 a 5 h);
--   lançada depois das 19h ou de madrugada -> 9h (o cliente recebe o aviso de 1 h antes às 8h).
-- Véspera (2-3 h) e mesmo dia (1 h): sem mudança.
-- Só vale para pré-reservas criadas a partir de 2026-12-08 21:00 UTC (18h Brasília): prazo já combinado com o cliente não muda.
-- Entre 2026-12-08 17:00 UTC e o corte continua a regra do PR #1458 (7+ dias: 12 h, madrugada vira 22h se sobrarem 4 h).
-- Mesmo cálculo no painel (login holdEnd/holdHrs) e no notificar (prazoFim). Idempotente.

create or replace function public._prazo_pre_fim(criado timestamptz, d date)
 returns timestamptz language sql stable set search_path to 'public'
as $$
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
  ), f as (select ini_local, dias, novo, ini_local + dur as fim_local from h)
  select (case
            -- 6 h (Rodrigo 2026-12-08): cairia entre 23h e 9h -> 22h do mesmo dia, se sobrarem 3 h; senão 9h do dia seguinte (regra de baixo)
            when dias >= 2 and novo and fim_local >= date_trunc('day', ini_local) + interval '23 hours'
                 and date_trunc('day', ini_local) + interval '22 hours' >= ini_local + interval '3 hours'
              then date_trunc('day', ini_local) + interval '22 hours'
            -- 7+ dias entre 08/12 14h e o corte (PR #1458): madrugada vira 22h do mesmo dia, se sobrarem 4 h
            when dias >= 7 and not novo and criado >= timestamptz '2026-12-08 17:00:00+00'
                 and (extract(hour from fim_local) >= 23 or extract(hour from fim_local) < 9)
                 and date_trunc('day', ini_local) + interval '22 hours' >= ini_local + interval '4 hours'
              then date_trunc('day', ini_local) + interval '22 hours'
            when dias >= 2 and extract(hour from fim_local) >= 23 then date_trunc('day', fim_local) + interval '1 day 9 hours'
            when dias >= 2 and extract(hour from fim_local) < 9 then date_trunc('day', fim_local) + interval '9 hours'
            -- véspera liberada à noite (caso pedido 77, 2026-11-19): não vence de madrugada, vai para as 8h do dia do passeio
            when dias = 1 and extract(hour from fim_local) >= 23 then date_trunc('day', fim_local) + interval '1 day 8 hours'
            when dias = 1 and extract(hour from fim_local) < 8 then date_trunc('day', fim_local) + interval '8 hours'
            else fim_local end) at time zone 'America/Sao_Paulo'
  from f
$$;

-- duração mostrada antes de lançar (painel do dono "fica segura por X h"): 7+ dias agora 6 h
create or replace function public._prazo_pre(d date)
 returns interval language sql stable set search_path to 'public'
as $$
  select case when d - (now() at time zone 'America/Sao_Paulo')::date >= 2 then interval '6 hours'
              when d - (now() at time zone 'America/Sao_Paulo')::date = 1 then
                case when public._epoca(d) in ('baixa', 'media') and public._feriadao(d, '{}'::text[]) is null
                     then interval '3 hours' else interval '2 hours' end
              else interval '1 hour' end
$$;
