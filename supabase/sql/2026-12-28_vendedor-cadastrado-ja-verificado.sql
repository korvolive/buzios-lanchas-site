-- publicar: auto
-- Rodrigo 28/12/2026: "sempre que eu colocar alguém como vendedor, automaticamente já verifica, pelo menos o WhatsApp.
-- O e-mail também seria bom. Porque se eu botei de vendedor é porque eu conheço."
--
-- Vendedor colocado pela equipe (painel: cadastrar_vendedor / definir_parceiro / aceitar pedido de vendedor,
-- ou dono, marinheiro e freelancer, que viram vendedor sozinhos) fica marcado como conhecido (vendedores.conhecido_em):
--   * o WhatsApp da conta fica confirmado (clientes.whatsapp_ok_em), se a conta tem WhatsApp;
--   * o e-mail da conta fica confirmado (auth.users.email_confirmed_at), se é um e-mail de verdade;
--   * a comissão nunca trava por falta de confirmação (vendedor_ok e verif_vendedores aceitam conhecido_em),
--     nem quando a conta só tem e-mail provisório (@sem-email) ou ainda não tem WhatsApp.
-- Só o sócio convidado por outro vendedor (convite de sócio, indicado_por) continua tendo que confirmar sozinho.
-- Idempotente. Funções recriadas com create or replace (mesma assinatura): as permissões ficam como estavam.

alter table public.vendedores add column if not exists conhecido_em timestamptz;

create or replace function public._vendedor_conhecido(uid uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'auth'
as $function$
begin
  if uid is null then return; end if;
  update public.vendedores set conhecido_em = now() where user_id = uid and conhecido_em is null;
  if not found and not exists (select 1 from public.vendedores where user_id = uid) then return; end if;
  update public.clientes set whatsapp_ok_em = now()
   where user_id = uid and whatsapp_ok_em is null and nullif(regexp_replace(coalesce(whatsapp, ''), '\D', '', 'g'), '') is not null;
  update auth.users set email_confirmed_at = now()
   where id = uid and email_confirmed_at is null and email is not null and email not ilike '%@sem-email.%';
end $function$;
revoke all on function public._vendedor_conhecido(uuid) from public, anon, authenticated;
grant execute on function public._vendedor_conhecido(uuid) to service_role;

create or replace function public.cadastrar_vendedor(uid uuid, teto numeric default 3)
 returns text
 language plpgsql
 security definer
 set search_path to 'public', 'auth'
as $function$
declare nm text; base text; cod text; num int;
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  teto := greatest(least(coalesce(teto, 3), 10), 1); -- teto da comissão do vendedor: 10% (Rodrigo 2026-10-24)
  if exists (select 1 from vendedores where user_id = uid) then
    update vendedores set ativo = true where user_id = uid;
    perform public._vendedor_conhecido(uid); -- Rodrigo 28/12: quem a equipe coloca como vendedor já fica verificado
    return (select codigo from vendedores where user_id = uid);
  end if;
  select coalesce(p.nome, c.nome, f.nome, (select m.nome from marinheiros m where m.user_id = u.id limit 1), split_part(u.email, '@', 1)) into nm from auth.users u
    left join clientes c on c.user_id = u.id left join perfis p on p.user_id = u.id left join freelancers f on f.user_id = u.id where u.id = uid;
  if nm is null then raise exception 'Usuário não encontrado'; end if;
  base := upper(left(regexp_replace(translate(split_part(nm, ' ', 1), 'ÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇáàâãäéèêëíìîïóòôõöúùûüç', 'AAAAAEEEEIIIIOOOOOUUUUCaaaaaeeeeiiiiooooouuuuc'), '[^A-Za-z]', '', 'g'), 10));
  if base = '' then base := 'VEND'; end if;
  insert into numeros_conta (user_id, numero) values (uid, nextval('numeros_conta_seq')) on conflict do nothing;
  select numero into num from numeros_conta where user_id = uid;
  cod := base || num;
  insert into vendedores (user_id, codigo, teto_pct) values (uid, cod, teto);
  insert into vendedor_codigos (codigo, user_id) values (cod, uid) on conflict do nothing;
  perform public._vendedor_conhecido(uid); -- Rodrigo 28/12: quem a equipe coloca como vendedor já fica verificado
  return cod;
end $function$;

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
  perform public._vendedor_conhecido(new.user_id); -- dono/marinheiro/freelancer é da equipe: já verificado (Rodrigo 28/12)
  return null;
end $function$;

create or replace function public.vendedor_ok(uid uuid)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public', 'auth'
as $function$
  select exists (select 1 from public.vendedores v where v.user_id = uid and v.conhecido_em is not null)
     or (exists (select 1 from auth.users u where u.id = uid and u.email_confirmed_at is not null and u.email not ilike '%@sem-email.%')
         and not exists (select 1 from public.clientes c where c.user_id = uid and c.whatsapp_ok_em is null));
$function$;

create or replace function public.verif_vendedores()
 returns table(user_id uuid, email_ok boolean, wa_ok boolean)
 language sql
 stable security definer
 set search_path to 'public', 'auth'
as $function$
  select v.user_id,
    v.conhecido_em is not null
      or exists (select 1 from auth.users u where u.id = v.user_id and u.email_confirmed_at is not null and u.email not ilike '%@sem-email.%'),
    v.conhecido_em is not null
      or not exists (select 1 from public.clientes c where c.user_id = v.user_id and c.whatsapp_ok_em is null)
  from public.vendedores v where v.ativo and (public.painel_le() or v.user_id = auth.uid());
$function$;

-- Vendedores de hoje que não vieram de convite de sócio: Rodrigo conhece todos (15/12 e 28/12).
do $$
declare r record;
begin
  for r in select user_id from public.vendedores where indicado_por is null and conhecido_em is null loop
    perform public._vendedor_conhecido(r.user_id);
  end loop;
end $$;
