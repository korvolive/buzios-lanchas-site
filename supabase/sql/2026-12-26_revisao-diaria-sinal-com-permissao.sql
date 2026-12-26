-- publicar: auto
-- Revisão diária 25/12: _sinal_com (só monta o texto do sinal) nasceu executável por qualquer um.
-- Só é chamada por dentro de funções SECURITY DEFINER (dono_aprovar, mb_libera_sinal_sozinho, liberar_sinal).
-- Idempotente.
do $$ begin
  if to_regprocedure('public._sinal_com(numeric,numeric,numeric,numeric,numeric)') is not null then
    revoke all on function public._sinal_com(numeric,numeric,numeric,numeric,numeric) from public, anon, authenticated;
    grant execute on function public._sinal_com(numeric,numeric,numeric,numeric,numeric) to service_role;
  end if;
end $$;
