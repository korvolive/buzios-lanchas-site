-- publicar: auto
-- Revisão diária 14/12: "pagar comissão" usava current_date (UTC); entre 21h e 23h59 de Brasília
-- já deixava marcar como paga na véspera do passeio. Agora usa o dia de Brasília.
-- create or replace mantém as permissões atuais (authenticated e service_role).
create or replace function public.pagar_comissao(pid bigint, sim boolean)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  if sim and exists (select 1 from pedidos where id = pid and data > (now() at time zone 'America/Sao_Paulo')::date) then
    raise exception 'depois_do_passeio' using errcode = 'P0001';
  end if;
  if sim and exists (select 1 from pedidos where id = pid and vendedor is not null and not public.vendedor_ok(vendedor)) then
    raise exception 'falta_confirmar' using errcode = 'P0001';
  end if;
  update pedidos set comissao_paga = case when sim then now() end where id = pid and vendedor is not null;
end $function$;
revoke execute on function public.pagar_comissao(bigint, boolean) from public, anon;
grant execute on function public.pagar_comissao(bigint, boolean) to authenticated, service_role;
