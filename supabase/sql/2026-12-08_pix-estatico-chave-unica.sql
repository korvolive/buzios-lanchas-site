-- publicar: auto
-- Rodrigo 2026-12-08: quando o cliente diz que não consegue pagar o Pix, o vigia manda sozinho o código
-- copia e cola e, se der, a chave Pix sem hífens (o Mercado Pago da Argentina pede 32 caracteres).
-- A chave digitada só casa com a reserva certa se nenhum outro Pix sem vencimento estiver esperando o
-- mesmo valor (ligarEstatico na edge asaas). Esta função diz ao vigia se pode mandar a chave.
-- Só leitura; security definer validado por painel_le_atend() (equipe de atendimento do painel).
create or replace function public.pix_estatico_chave_unica(p_pedido bigint)
returns table(unica boolean, valor numeric)
language sql stable security definer set search_path to 'public' as $$
  select (e.pago_asaas is null and e.criado_em >= now() - interval '3 days'
          and (select count(*) from public.pix_estatico o
                where o.pago_asaas is null and o.criado_em >= now() - interval '3 days'
                  and abs(o.valor - e.valor) < 0.005) = 1) as unica, e.valor
    from public.pix_estatico e
   where public.painel_le_atend() and e.pedido = p_pedido;
$$;
revoke all on function public.pix_estatico_chave_unica(bigint) from public, anon;
grant execute on function public.pix_estatico_chave_unica(bigint) to authenticated;
