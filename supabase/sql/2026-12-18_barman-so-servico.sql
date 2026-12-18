-- publicar: auto
-- Rodrigo 18/12: o barman passa a ser só o serviço. Bebidas e insumos o cliente pede no Duo (Bebidas e comidas a bordo) ou leva.
-- Tira o cardápio das empresas de barman (fica guardado, inativo), empresa nova não ganha cardápio e o painel não cria mais itens.
-- Pedidos antigos guardam os itens deles. Idempotente.

update public.barman_bebidas set ativo = false where ativo;

create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  return; -- barman = só o serviço (18/12)
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;

create or replace function public.barman_bebida_salvar(p_id bigint, p_nome text, p_detalhe text, p_neto numeric, p_ativo boolean default true, p_barman uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu());
begin
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null and not exists (select 1 from public.barman_bebidas where id = p_id and barman = b) then raise exception 'NAO_E_SEU'; end if;
  if p_id is not null and not coalesce(p_ativo, true) then
    update public.barman_bebidas set ativo = false where id = p_id; return p_id;
  end if;
  raise exception 'SO_SERVICO'; -- barman = só o serviço (18/12): sem cardápio
end $$;
revoke all on function public.barman_bebida_salvar(bigint, text, text, numeric, boolean, uuid) from public, anon;
grant execute on function public.barman_bebida_salvar(bigint, text, text, numeric, boolean, uuid) to authenticated;
