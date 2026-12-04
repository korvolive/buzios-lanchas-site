-- publicar: auto
-- 01/12/2026 (Rodrigo, caso Matheus Miss Bardot 10h): "altera essa trava para que eu consiga mandar uma ordem, mesmo em cima da hora".
-- A venda de hoje fecha 1 h antes do passeio. Agora, quando o lançamento vem com ordem direta do Rodrigo
-- (anotação "ORDEM (Rodrigo..." que a ponte/Diretor grava) ou é feito pelo administrador, passa até a hora do início.
-- Depois que o passeio começou continua recusado. O pagamento (função asaas) também aceita até o início nesses casos.
-- Idempotente. (CASE dentro do IF quebrava o plpgsql: o THEN do CASE fechava o IF; trocado por multiplicação.)
create or replace function public._ordem_rodrigo_txt(t text) returns boolean
  language sql immutable set search_path to 'public'
as $f$ select coalesce(t, '') ~* 'ORDEM \(Rodrigo' $f$;

create or replace function public.ordem_rodrigo_bloqueio(bid bigint) returns boolean
  language sql stable security definer set search_path to 'public'
as $f$ select exists (select 1 from public.anotacoes a where a.bloqueio_id = bid and public._ordem_rodrigo_txt(a.obs)) $f$;
revoke all on function public.ordem_rodrigo_bloqueio(bigint) from public, anon, authenticated;
grant execute on function public.ordem_rodrigo_bloqueio(bigint) to service_role;

do $do$
declare def text;
begin
  def := pg_get_functiondef('public.lancar_pedido_operador'::regproc);
  if position('Horário de hoje já começou' in def) = 0 then
    def := replace(def,
      $a$     and public.inicio_combinado(p_data, p_horario, p_hora_ini, null) - interval '1 hour' <= (now() at time zone 'America/Sao_Paulo') then
    raise exception 'Horário de hoje já fechado para venda (fecha 1 h antes do passeio)'; end if;$a$,
      $a$     and public.inicio_combinado(p_data, p_horario, p_hora_ini, null)
         - interval '1 hour' * (not (public.e_admin() or public._ordem_rodrigo_txt(p_obs)))::int
         <= (now() at time zone 'America/Sao_Paulo') then
    if public.e_admin() or public._ordem_rodrigo_txt(p_obs) then raise exception 'Horário de hoje já começou'; end if;
    raise exception 'Horário de hoje já fechado para venda (fecha 1 h antes do passeio)'; end if;$a$);
    if position('Horário de hoje já começou' in def) = 0 then raise exception 'lancar_pedido_operador mudou: ajuste o SQL'; end if;
    execute def;
  end if;
end $do$;
