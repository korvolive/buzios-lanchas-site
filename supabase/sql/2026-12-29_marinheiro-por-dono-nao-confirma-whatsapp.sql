-- publicar: auto
-- Revisão diária 28/12/2026: o gatilho de equipe (donos, marinheiros, freelancers) confirmava WhatsApp e e-mail da conta
-- (_vendedor_conhecido) também quando quem cadastrava era um dono (cadastrar_marinheiro é aberto a donos, só pede o e-mail).
-- WhatsApp/e-mail confirmados servem de prova de identidade (ligar passeios e convites à conta), então só a equipe da
-- Búzios (administrador) ou o próprio servidor podem marcar "conhecido". Dono cadastrando marinheiro continua criando
-- o vendedor normalmente; a conta só não fica confirmada sem prova. Idempotente; mesma assinatura (permissões mantidas).

create or replace function public.tg_equipe_vendedor()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if tg_table_name = 'donos' then
    if public.e_exemplo(to_jsonb(new)->>'lancha') then return null; end if; -- lancha de exemplo não conta
  end if;
  perform public.criar_vendedor_auto(new.user_id);
  -- Rodrigo 28/12: "se eu botei de vendedor é porque eu conheço" -> só quando é o administrador ou o servidor
  if public.e_admin() or coalesce(current_setting('role', true), '') not in ('authenticated', 'anon') then
    perform public._vendedor_conhecido(new.user_id);
  end if;
  return null;
end $function$;
revoke all on function public.tg_equipe_vendedor() from public, anon, authenticated;
