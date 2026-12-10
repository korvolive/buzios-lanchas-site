-- publicar: auto
-- Planilha de lucro (Rodrigo 2026-12-10): a taxa do Asaas e a do PayPal não podem contar como lucro.
-- Cada passeio passa a devolver 'taxa' = sinal registrado menos o que realmente caiu na conta:
--   Asaas (Pix e cartão): sinal da cobrança menos o líquido (netValue; antecipado = líquido da antecipação).
--     Cobrança de grupo: o líquido da cobrança real é dividido entre as lanchas pelo sinal de cada uma.
--     No cartão o cliente paga um acréscimo; se ele cobrir mais que a taxa, a taxa sai negativa (o que sobrou é dinheiro que entrou).
--   PayPal: cada saque que caiu no Asaas (paypal_entradas) é dividido entre os pedidos pagos desde o saque anterior,
--     pelo sinal de cada um. Pedido cujo saque ainda não caiu: taxa 0 (o acréscimo de 13% cobre a taxa e o câmbio).
--   Sinal lançado à mão (Pix direto, dinheiro): sem taxa.
-- O painel desconta a taxa da receita (Miss Bardot) ou da comissão (outras lanchas); ela não aparece nem como custo nem como lucro.
-- Idempotente.
create or replace function public.relatorio_lucro(p_ini date, p_fim date)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
declare r jsonb;
begin
  if not public.e_admin() then raise exception 'admin'; end if;
  if p_ini is null or p_fim is null or p_fim < p_ini or p_fim - p_ini > 400 then raise exception 'periodo'; end if;
  with
  -- Asaas: uma linha por pedido (a cobrança de grupo vira uma linha por lanchas com asaas_real = cobrança real)
  aq as (
    select g.pedido, g.sinal::numeric as s, coalesce(g.asaas_real, g.asaas_id) as k
    from pagamentos_asaas g where coalesce(g.sinal, 0) > 0
  ),
  ak as (
    select coalesce(m.asaas_real, m.asaas_id) as k, max(m.liquido) as liq
    from pagamentos_asaas m
    where m.asaas_real is null and m.liquido is not null and m.status in ('RECEIVED', 'CONFIRMED', 'RECEIVED_IN_CASH')
    group by 1
  ),
  ast as (
    select aq.pedido, sum(aq.s - ak.liq * aq.s / nullif(t2.ts, 0)) as taxa
    from aq join ak on ak.k = aq.k
    join (select k, sum(s) as ts from aq group by k) t2 on t2.k = aq.k
    group by aq.pedido
  ),
  -- PayPal: pedidos pagos e o saque que os trouxe (o primeiro que caiu no mesmo dia do pagamento ou depois)
  pq as (
    select coalesce((pt->>'pedido')::bigint, pp.pedido) as pedido, (pp.pago_em at time zone 'America/Sao_Paulo')::date as dia
    from pagamentos_pp pp
    left join lateral jsonb_array_elements(case when jsonb_typeof(pp.partes) = 'array' then pp.partes else '[]'::jsonb end) pt on true
    where pp.captura is not null and pp.pago_em is not null
  ),
  pz as (
    select pq.pedido, coalesce(x.sinal_valor, 0)::numeric as s,
      (select e.data from paypal_entradas e where e.data >= pq.dia order by e.data limit 1) as saque
    from pq join pedidos x on x.id = pq.pedido
  ),
  ps as (
    select pz.saque, sum(pz.s) as ts, (select sum(e.valor) from paypal_entradas e where e.data = pz.saque) as caiu
    from pz where pz.saque is not null group by pz.saque
  ),
  ppt as (
    select pz.pedido,
      -- só usa a proporção se ela fizer sentido (entre 85% e 115% do sinal); fora disso o saque juntou outra coisa
      sum(case when ps.ts > 0 and ps.caiu / ps.ts between 0.85 and 1.15 then pz.s - ps.caiu * pz.s / ps.ts else 0 end) as taxa
    from pz join ps on ps.saque = pz.saque group by pz.pedido
  ),
  t as (
    select b.id, b.data, b.horario, b.lancha, coalesce(l.nome, b.lancha) as nome, a.cliente, a.origem,
      a.valor::numeric as v, coalesce(nullif(p.sinal_valor, 0), a.sinal, 0)::numeric as s, a.neto_dono, p.repasse_dono,
      coalesce(p.cupom_dono, 0) as cd,
      (b.lancha = 'miss-bardot') as mb,
      (coalesce(btrim(a.ajudante), '') <> '' or a.ajudante_id is not null) as aj,
      case when p.vendedor is not null and p.preco_cliente > p.preco_base then least(p.preco_cliente - p.preco_base, a.valor) else 0 end as vend,
      coalesce((select round(sum(coalesce(ast.taxa, 0) + coalesce(ppt.taxa, 0)), 2)
                from pedidos q left join ast on ast.pedido = q.id left join ppt on ppt.pedido = q.id
                where q.bloqueio_id = b.id), 0) as tx
    from bloqueios b
    join anotacoes a on a.bloqueio_id = b.id
    left join lanchas l on l.slug = b.lancha
    left join lateral (select * from pedidos x where x.bloqueio_id = b.id and x.status = 'aprovado' order by x.id desc limit 1) p on true
    where b.data between p_ini and p_fim
      and b.revenda is null and coalesce(b.status_manual, '') <> 'revenda'
      and a.valor > 0
      and (b.lancha = 'miss-bardot' or (a.origem = 'buzios' and (coalesce(a.sinal, 0) > 0 or p.id is not null)))
  )
  select jsonb_build_object(
    'passeios', coalesce((select jsonb_agg(jsonb_build_object(
        'id', id, 'data', data, 'horario', horario, 'lancha', nome, 'cliente', left(coalesce(cliente, ''), 60), 'mb', mb, 'aj', aj,
        'valor', v, 'sinal', s, 'vendedor', vend, 'taxa', tx,
        'dono', case when mb then 0
                     when repasse_dono is not null then repasse_dono + greatest(v - s, 0)
                     else coalesce(neto_dono, public.preco_neto_tabela(lancha, data, horario)) - cd end
      ) order by data, horario) from t), '[]'::jsonb),
    'custos', coalesce((select jsonb_agg(to_jsonb(c) order by c.grupo, c.tipo <> 'mensal', c.id) from lucro_custos c), '[]'::jsonb),
    'gastos', coalesce((select jsonb_agg(to_jsonb(g) order by g.data, g.id) from lucro_gastos g where g.data between p_ini and p_fim), '[]'::jsonb)
  ) into r;
  return r;
end $$;
revoke all on function public.relatorio_lucro(date, date) from public, anon;
grant execute on function public.relatorio_lucro(date, date) to authenticated;
