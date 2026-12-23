-- publicar: auto
-- Botão "Aceita barman" nos ajustes de cada lancha (Rodrigo 23/12/2026): só o administrador liga/desliga lanchas.barman_ok.
-- Antes só mudava por SQL. Idempotente.
create or replace function public.definir_barman_ok(s text, ligado boolean)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null or not public.e_admin() then raise exception 'so_admin'; end if;
  update public.lanchas set barman_ok = coalesce(ligado, false), atualizado_em = now() where slug = s;
  if not found then raise exception 'lancha'; end if;
end $function$;

revoke all on function public.definir_barman_ok(text, boolean) from public, anon;
grant execute on function public.definir_barman_ok(text, boolean) to authenticated;
