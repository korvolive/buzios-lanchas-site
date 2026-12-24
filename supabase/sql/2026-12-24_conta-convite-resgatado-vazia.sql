-- publicar: auto
-- Revisão diária 23/12: a conta criada pelo convite por e-mail entra sozinha logo depois de criada
-- (last_sign_in_at segundos depois); quando o convite é resgatado pela conta do WhatsApp da pessoa,
-- a conta do e-mail fica vazia mas nunca era juntada (exigia nunca ter entrado).
-- Agora conta que só teve a entrada automática (até 10 min depois de criada) e cujo convite já foi
-- resgatado conta como vazia; o resto das condições não muda (7 dias, sem nenhum dado).
create or replace function public._conta_vazia(u uuid)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public', 'auth'
as $function$
  select exists (select 1 from auth.users x where x.id = u
                   and x.created_at < now() - interval '7 days'
                   and (x.last_sign_in_at is null
                        or (x.last_sign_in_at <= x.created_at + interval '10 minutes'
                            and exists (select 1 from public.convites v
                                         where lower(v.email) = lower(x.email) and v.resgatado_em is not null))))
     and not exists (select 1 from public.clientes where user_id = u)
     and not exists (select 1 from public.perfis where user_id = u)
     and not exists (select 1 from public.pedidos where cliente = u)
     and not exists (select 1 from public.anotacoes where cliente_conta = u)
     and not exists (select 1 from public.conversas where cliente = u)
     and not exists (select 1 from public.cupons where cliente = u)
     and not exists (select 1 from public.creditos where cliente = u)
     and not exists (select 1 from public.avaliacoes where cliente = u)
     and not exists (select 1 from public.asaas_clientes where user_id = u)
     and not exists (select 1 from public.admins where user_id = u)
     and not exists (select 1 from public.papeis_painel where user_id = u)
     and not exists (select 1 from public.cliente_vendedor where cliente = u or vendedor = u)
     and not exists (select 1 from public.convites_socio where de = u or usado_por = u)
     and not exists (select 1 from public.ajudantes where user_id = u)
     and not exists (select 1 from public.pix_donos where user_id = u)
     and not public.e_equipe(u);
$function$;

revoke all on function public._conta_vazia(uuid) from public, anon, authenticated;
grant execute on function public._conta_vazia(uuid) to service_role;
