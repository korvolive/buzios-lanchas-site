-- publicar: auto
-- Rodrigo 2026-12-08 ("alguem ja leu o qrcode atraves do uai beach? eu nao to conseguindo acompanhar isso").
-- Quadro em Usuários › Vendedores: para cada parceiro/vendedor ativo, no período escolhido,
--   abriu     = aparelhos diferentes que abriram o site pelo QR/link (vendedor_funil 'abriu');
--   whatsapp  = aparelhos que confirmaram o código do WhatsApp (vendedor_funil 'codigo');
--   cadastros = clientes que ficaram ligados a ele (cliente_vendedor);
--   pedidos   = pedidos do site no nome dele + vendas lançadas por ele (vendas_manuais);
--   sinais    = desses pedidos do site, os que já têm pagamento (Asaas, PayPal ou comprovante).
-- Só o administrador recebe linhas (e_admin); sem dado pessoal de cliente, só contagens.

create or replace function public.resultado_vendedores(p_dias int default 30)
 returns table(vendedor uuid, codigo text, parceiro boolean, abriu bigint, whatsapp bigint, cadastros bigint, pedidos bigint, sinais bigint)
 language sql stable security definer set search_path to 'public'
as $$
  with d as (select now() - make_interval(days => greatest(1, least(coalesce(p_dias, 30), 400))) as ini),
  v as (select x.user_id, x.codigo, coalesce(x.parceiro, false) as parceiro from vendedores x where x.ativo and public.e_admin()),
  f as (select upper(fu.vendedor) as cod,
               count(distinct fu.sid) filter (where fu.etapa = 'abriu')  as abriu,
               count(distinct fu.sid) filter (where fu.etapa = 'codigo') as whatsapp
          from vendedor_funil fu, d where fu.criado_em > d.ini group by 1),
  c as (select cv.vendedor, count(*) as n from cliente_vendedor cv, d where cv.criado_em > d.ini group by 1),
  p as (select pe.vendedor, count(*) as n,
               count(*) filter (where pe.comprovante_em is not null
                 or exists (select 1 from pagamentos_asaas a where a.pedido = pe.id and a.pago_em is not null)
                 or exists (select 1 from pagamentos_pp g where g.pedido = pe.id and (g.pago_em is not null or g.captura is not null))) as pagos
          from pedidos pe, d where pe.vendedor is not null and pe.criado_em > d.ini group by 1),
  m as (select vm.vendedor, count(*) as n from vendas_manuais vm, d where vm.criado_em > d.ini group by 1)
  select v.user_id, v.codigo, v.parceiro,
         coalesce(f.abriu, 0), coalesce(f.whatsapp, 0), coalesce(c.n, 0),
         coalesce(p.n, 0) + coalesce(m.n, 0), coalesce(p.pagos, 0)
    from v
    left join f on f.cod = upper(v.codigo)
    left join c on c.vendedor = v.user_id
    left join p on p.vendedor = v.user_id
    left join m on m.vendedor = v.user_id
   order by 4 desc, 6 desc, 7 desc, v.codigo;
$$;
revoke all on function public.resultado_vendedores(int) from public, anon;
grant execute on function public.resultado_vendedores(int) to authenticated;
