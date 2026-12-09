-- publicar: auto
-- Revisão diária 2026-12-09: resultado_vendedores passa a contar como "sinal" também o pedido que faz parte de um
-- grupo pago numa cobrança só (o pagamento fica no pedido principal e as outras partes em pagamentos_asaas.partes).
-- Resto igual a 2026-12-09_whatsapp-link-vendedor-cliques.sql (mesma assinatura, com a coluna lancha). Idempotente.

create or replace function public.resultado_vendedores(p_dias int default 30)
 returns table(vendedor uuid, codigo text, parceiro boolean, abriu bigint, lancha bigint, whatsapp bigint, cadastros bigint, pedidos bigint, sinais bigint)
 language sql stable security definer set search_path to 'public'
as $$
  with d as (select now() - make_interval(days => greatest(1, least(coalesce(p_dias, 30), 400))) as ini),
  v as (select x.user_id, x.codigo, coalesce(x.parceiro, false) as parceiro from vendedores x where x.ativo and public.e_admin()),
  f as (select upper(fu.vendedor) as cod,
               count(distinct fu.sid) filter (where fu.etapa = 'abriu')  as abriu,
               count(distinct fu.sid) filter (where fu.etapa = 'lancha') as lancha,
               count(distinct fu.sid) filter (where fu.etapa in ('wa_clique', 'wa_vendedor', 'codigo')) as whatsapp
          from vendedor_funil fu, d where fu.criado_em > d.ini group by 1),
  c as (select cv.vendedor, count(*) as n from cliente_vendedor cv, d where cv.criado_em > d.ini group by 1),
  p as (select pe.vendedor, count(*) as n,
               count(*) filter (where pe.comprovante_em is not null
                 or exists (select 1 from pagamentos_asaas a where a.pago_em is not null
                   and (a.pedido = pe.id or (jsonb_typeof(a.partes) = 'array'
                        and exists (select 1 from jsonb_array_elements(a.partes) e where (e->>'pedido')::bigint = pe.id))))
                 or exists (select 1 from pagamentos_pp g where g.pedido = pe.id and (g.pago_em is not null or g.captura is not null))) as pagos
          from pedidos pe, d where pe.vendedor is not null and pe.criado_em > d.ini group by 1),
  m as (select vm.vendedor, count(*) as n from vendas_manuais vm, d where vm.criado_em > d.ini group by 1)
  select v.user_id, v.codigo, v.parceiro,
         coalesce(f.abriu, 0), coalesce(f.lancha, 0), coalesce(f.whatsapp, 0), coalesce(c.n, 0),
         coalesce(p.n, 0) + coalesce(m.n, 0), coalesce(p.pagos, 0)
    from v
    left join f on f.cod = upper(v.codigo)
    left join c on c.vendedor = v.user_id
    left join p on p.vendedor = v.user_id
    left join m on m.vendedor = v.user_id
   order by 4 desc, 7 desc, 8 desc, v.codigo;
$$;
revoke all on function public.resultado_vendedores(int) from public, anon;
grant execute on function public.resultado_vendedores(int) to authenticated;
