-- publicar: auto
-- Rodrigo 27/12/2026: o cupom de boas-vindas do site sai do ar (pop-up e cupom para conta nova).
-- Cupom continua só para quem vem por parceiro/vendedor com cupom e para cliente que ganhou depois do passeio (aval_ativo não muda).
-- Cupons já emitidos não mudam. Para voltar: update public.cupom_site_config set ativo = true where id = 1;
update public.cupom_site_config set ativo = false where id = 1 and ativo;

-- o site pergunta se o pop-up pode aparecer (só true/false)
create or replace function public.cupom_site_ativo()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select c.ativo from public.cupom_site_config c where c.id = 1), false)
$$;
revoke all on function public.cupom_site_ativo() from public;
grant execute on function public.cupom_site_ativo() to anon, authenticated, service_role;
