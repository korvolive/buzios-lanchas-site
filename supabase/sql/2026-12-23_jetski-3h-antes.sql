-- publicar: auto
-- Jet ski só com 3 h de aviso (Rodrigo 2026-12-23: a Búzios Jet Ski atende sempre, desde que avisada com 3 h).
-- Vale para o site (pedido com jet ski), para o Lucas (jetski_cotar / lancar_reserva_com_jetski) e para o jet ski depois
-- (já era 3 h antes da saída da lancha, que é mais cedo). Idempotente: só altera a função se a regra ainda não estiver nela.
-- Não vale para o administrador nem para o jet ski já segurado numa pré-reserva (aprovação depois do lançamento).

-- 1) horários livres (Lucas e mensagens de erro): só inícios a partir de agora + 3 h
create or replace function public._jetski_livres(p_jetski uuid, p_data date, p_lancha text, p_horario text, p_hi text, p_hf text, p_tot integer)
 returns text[]
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(array_agg(to_char(make_time(s / 60, s % 60, 0), 'HH24:MI') order by s), '{}')
  from public.jetski_janela(p_horario, p_hi, p_hf) w, generate_series(w.ini + 60, w.fim - 60 - p_tot, 30) s
  where w.ini is not null and w.fim is not null and p_tot > 0
    and (p_data + make_time(s / 60, s % 60, 0)) >= (now() at time zone 'America/Sao_Paulo') + interval '3 hours'
    and not public.jetski_choca(p_jetski, p_data, make_time(s / 60, s % 60, 0), make_time(s / 60, s % 60, 0) + make_interval(mins => p_tot), p_lancha, null)
$function$;

-- 2) lançamento do Lucas e 3) pedido do site: recusa jet ski que começa em menos de 3 h
do $$
declare d text;
begin
  d := pg_get_functiondef('public.lancar_reserva_com_jetski(text,date,text,integer,text,text,text,text,text,numeric,numeric,text,text,text,uuid,integer,text,boolean,boolean)'::regprocedure);
  if position('JETSKI_PRAZO' in d) = 0 then
    d := replace(d,
      '    if public.jetski_choca(p_jetski, p_data, k.ini, k.ini + make_interval(mins => k.tot), p_lancha, null) then',
      '    if (p_data + k.ini) < (now() at time zone ''America/Sao_Paulo'') + interval ''3 hours'' and not public.e_admin() then
      raise exception ''JETSKI_PRAZO: o jet ski precisa de 3 h de aviso. Livres para %: %'', public.jetski_min_txt(k.tot),
        coalesce(nullif(array_to_string(public._jetski_livres(p_jetski, p_data, p_lancha, p_horario, p_hora_ini, p_hora_fim, k.tot), '', ''), ''''), ''nenhum'');
    end if;
    if public.jetski_choca(p_jetski, p_data, k.ini, k.ini + make_interval(mins => k.tot), p_lancha, null) then');
    if position('JETSKI_PRAZO' in d) = 0 then raise exception 'lancar_reserva_com_jetski: trecho não encontrado'; end if;
    execute d;
  end if;

  d := pg_get_functiondef('public.tg_pedido_jetski()'::regprocedure);
  if position('JETSKI_PRAZO' in d) = 0 then
    d := replace(d,
      '  if new.jetski_solo and new.jetski_min is null then',
      '  if escolha and not segurado and auth.uid() is not null and not public.e_admin() and coalesce(current_setting(''app.jetski_troca'', true), '''') <> ''1''
     and (new.data + new.jetski_ini) < (now() at time zone ''America/Sao_Paulo'') + interval ''3 hours'' then
    raise exception ''JETSKI_PRAZO: o jet ski precisa ser reservado com pelo menos 3 h de antecedência.''; end if;
  if new.jetski_solo and new.jetski_min is null then');
    if position('JETSKI_PRAZO' in d) = 0 then raise exception 'tg_pedido_jetski: trecho não encontrado'; end if;
    execute d;
  end if;
end $$;

grant execute on function public.lancar_reserva_com_jetski(text,date,text,integer,text,text,text,text,text,numeric,numeric,text,text,text,uuid,integer,text,boolean,boolean) to authenticated, service_role;
