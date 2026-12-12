-- publicar: auto
-- Revisão diária 12/12: registrar_ref_vendedor (PR #1529) aceitava operador do painel. Chamando a RPC direto, um operador podia
-- ligar o telefone de qualquer cliente a um vendedor (sobrescrevendo a ref de outro) e marcar o lead como confirmado,
-- desviando comissão. O painel só chama a função quando é admin; agora o banco exige admin ou o servidor (service_role).
-- Idempotente: create or replace mantém os grants.
do $$
declare s text; n text;
begin
  s := pg_get_functiondef('public.registrar_ref_vendedor(text, text)'::regprocedure);
  n := replace(s,
    'if not (public.e_admin() or coalesce(public.papel_painel() = ''operador'', false) or coalesce(auth.role(), '''') = ''service_role'') then',
    'if not (public.e_admin() or coalesce(auth.role(), '''') = ''service_role'') then');
  if n <> s then execute n; end if;
end $$;
grant execute on function public.registrar_ref_vendedor(text, text) to authenticated, service_role;
