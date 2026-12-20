-- publicar: auto
-- Virada (31/12 à noite) sem horário informado vale 22h às 5h (2026-12-20).
-- Antes, sem hora_ini, o banco contava 20h às 4h (inicio_passeio, _janela_min) e os avisos/prazos usavam 20h.
-- Não depende do Lucas mandar o horário: consulta ou pedido 'noite' que chega sem hora ganha 22:00-05:00;
-- com só a saída, a volta é 7 horas depois. Idempotente (create or replace mantém as permissões).

create or replace function public.inicio_passeio(d date, h text)
 returns timestamp without time zone
 language sql
 immutable
as $function$
  select d + case h when 'tarde' then time '14:00' when 'noite' then time '22:00' else time '10:00' end
$function$;

create or replace function public._janela_min(h text, hi text, hf text)
 returns int4range
 language sql
 immutable
 set search_path to 'public'
as $function$
  select case
    when public._hm_min(hi) is not null and public._hm_min(hf) is not null then
      int4range(public._hm_min(hi), public._hm_min(hf) + case when public._hm_min(hf) <= public._hm_min(hi) then 1440 else 0 end)
    else case h when 'manha' then int4range(600, 840) when 'tarde' then int4range(840, 1080)
                when 'dia' then int4range(600, 1020) when 'noite' then int4range(1320, 1740) end
  end
$function$;

create or replace function public.tg_noite_horario_padrao()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  if new.horario = 'noite' then
    if coalesce(new.hora_ini, '') !~ '^\d{1,2}:\d{2}' then
      new.hora_ini := '22:00';
      new.hora_fim := '05:00';
    elsif coalesce(new.hora_fim, '') !~ '^\d{1,2}:\d{2}' then
      new.hora_fim := to_char(substr(new.hora_ini, 1, 5)::time + interval '7 hours', 'HH24:MI');
    end if;
  end if;
  return new;
end
$function$;

-- nome começa com a000 para rodar antes das outras regras de horário (a00_hora_extra_janela etc.)
drop trigger if exists a000_noite_horario on public.consultas;
create trigger a000_noite_horario before insert or update of horario, hora_ini, hora_fim on public.consultas
  for each row execute function public.tg_noite_horario_padrao();
drop trigger if exists a000_noite_horario on public.pedidos;
create trigger a000_noite_horario before insert or update of horario, hora_ini, hora_fim on public.pedidos
  for each row execute function public.tg_noite_horario_padrao();
