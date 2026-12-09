-- SUBSTITUÍDO por 2026-12-08_prazo-6-horas.sql (que recria _prazo_pre_fim com a regra das 6 horas). Não reaplicar este.
-- Rodrigo 2026-12-08 (caso pedido 168, Spartana 01/01, aprovado 12:53 e prazo até 09:00 do dia seguinte = 20 h, "muito tempo").
-- Regra nova, só para passeio a 7+ dias: se as 12 h caírem entre 23h e 9h (Brasília), o prazo vence às 22h do MESMO dia
-- da pré-reserva, desde que sobrem pelo menos 4 h. Se não sobrarem 4 h (pré-reserva depois das 18h), continua indo para as 9h.
-- Ex.: 09:00 -> 21:00 (igual); 12:53 -> 22:00; 18:00 -> 22:00; 19:00 -> 09:00 do dia seguinte.
-- Só vale para pré-reservas criadas a partir de 2026-12-08 17:00 UTC (14h Brasília): prazo já combinado (ex.: pedido 168) não muda.
-- 2 a 6 dias, véspera e mesmo dia: sem mudança. Mesmo cálculo no painel (login holdEnd) e no notificar (prazoFim). Idempotente.

create or replace function public._prazo_pre_fim(criado timestamptz, d date)
 returns timestamptz language sql stable set search_path to 'public'
as $$
  with x as (
    select (criado at time zone 'America/Sao_Paulo') as ini_local,
           d - (criado at time zone 'America/Sao_Paulo')::date as dias
  ), h as (
    select ini_local, dias,
           case when dias >= 7 then interval '12 hours'
                when dias >= 2 then interval '6 hours'
                when dias = 1 then
                  case when public._epoca(d) in ('baixa', 'media') and public._feriadao(d, '{}'::text[]) is null
                       then interval '3 hours' else interval '2 hours' end
                else interval '1 hour' end as dur
    from x
  ), f as (select ini_local, dias, ini_local + dur as fim_local from h)
  select (case
            -- 7+ dias (Rodrigo 2026-12-08): madrugada vira 22h do mesmo dia, se sobrarem 4 h
            when dias >= 7 and criado >= timestamptz '2026-12-08 17:00:00+00'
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
