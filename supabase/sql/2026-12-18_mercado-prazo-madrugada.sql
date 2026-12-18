-- publicar: auto
-- Rodrigo 18/12: o cliente não pode pedir de madrugada (o Duo abre às 9h e precisa ser avisado).
-- Regra única: prazo = início do passeio - antecedência; se esse prazo cair antes das 9h, o pedido fecha às 19h da véspera.
-- Ex.: passeio 10h -> até 19h do dia anterior; passeio 14h -> até 10h do dia. Vale no site, no /pagar/ e no servidor. Idempotente.
create or replace function public.mercado_prazo(m uuid, d date, horario text, hora_ini text)
returns timestamptz language sql stable security definer set search_path to 'public' as $$
  with x as (select public.passeio_inicio(d, horario, hora_ini)
                    - make_interval(hours => coalesce((select antecedencia_h from public.mercados where id = m), 4)) as lim)
  select case when (lim at time zone 'America/Sao_Paulo')::time < time '09:00'
              then (((lim at time zone 'America/Sao_Paulo')::date - 1) + time '19:00') at time zone 'America/Sao_Paulo'
              else lim end
    from x
$$;
revoke all on function public.mercado_prazo(uuid, date, text, text) from public, anon, authenticated;
grant execute on function public.mercado_prazo(uuid, date, text, text) to service_role;

create or replace function public.mercado_tarde(m uuid, d date, horario text, hora_ini text)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select d is null or now() > public.mercado_prazo(m, d, horario, hora_ini)
$$;
