-- publicar: auto
-- Revisão diária 06/12/2026. Idempotente.
-- 1) A junção noturna de contas repetidas (22:15) só apaga conta vazia criada há mais de 7 dias: a conta que o
--    convite por e-mail acabou de criar (link mágico ainda não usado) não some antes de o cliente clicar.
--    Também deixa de ser "vazia" a conta ligada a vendedor, convite de sócio, ajudante ou Pix de dono.
-- 2) lista_usuarios() deixa de ser executável por anon (o drop/create de 05/12 devolveu o grant padrão a PUBLIC).

create or replace function public._conta_vazia(u uuid)
 returns boolean language sql stable security definer set search_path to 'public', 'auth'
as $$
  select exists (select 1 from auth.users x where x.id = u and x.last_sign_in_at is null
                   and x.created_at < now() - interval '7 days')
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
$$;
revoke all on function public._conta_vazia(uuid) from public, anon, authenticated;
grant execute on function public._conta_vazia(uuid) to service_role;

revoke all on function public.lista_usuarios() from public, anon;
grant execute on function public.lista_usuarios() to authenticated, service_role;
