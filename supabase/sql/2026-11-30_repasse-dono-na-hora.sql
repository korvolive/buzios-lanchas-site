-- publicar: auto
-- Rodrigo 2026-11-30 (ordem direta): a parte do dono sai assim que o dinheiro do pedido cai na conta da Búzios, sem esperar
-- os 7 dias de arrependimento (função asaas, donoLiberaEm, PR #1388). Aqui:
-- 1) meu_saldo_v2: libera_em passa a ser o dia do pagamento (antes: pagamento + 7 ou passeio - 7).
-- 2) revisao_dados: alerta repasse_dono_parado quando a parte do dono não saiu 3 dias depois do pagamento (antes: depois da data dos 7 dias).
-- Idempotente.
create or replace function public.meu_saldo_v2()
 returns table(tipo text, pedido bigint, lancha text, data date, horario text, valor numeric, liberado boolean, libera_em date)
 language sql stable security definer
 set search_path to 'public'
as $function$
  with hoje as (select (now() at time zone 'America/Sao_Paulo')::date d),
  dono as (
    select p.id, p.lancha, p.data, p.horario, p.repasse_dono,
      (coalesce((select min(x.pago_em) from (
                select a.pago_em from pagamentos_asaas a where a.pedido = p.id and a.pago_em is not null
                union all select g.pago_em from pagamentos_pp g where g.pedido = p.id and g.pago_em is not null and g.captura is not null) x)
              at time zone 'America/Sao_Paulo', now() at time zone 'America/Sao_Paulo'))::date as libera
    from pedidos p
    where p.status = 'aprovado' and coalesce(p.repasse_dono, 0) > 0 and p.lancha <> 'miss-bardot'
      and p.lancha in (select d.lancha from donos d where d.user_id = auth.uid())
      and (exists (select 1 from pagamentos_asaas a where a.pedido = p.id and a.pago_em is not null and (a.wallet_id is null or coalesce(a.repasse, 0) = 0))
        or (exists (select 1 from pagamentos_pp g where g.pedido = p.id and g.pago_em is not null and g.captura is not null)
            and not exists (select 1 from pagamentos_asaas a where a.pedido = p.id and a.pago_em is not null)))
      and not exists (select 1 from repasses_pp r where r.pedido = p.id)
  )
  select 'dono'::text, dono.id, dono.lancha, dono.data, dono.horario, dono.repasse_dono, dono.libera <= hoje.d, dono.libera
  from dono, hoje
  union all
  select 'comissao'::text, p.id, p.lancha, p.data, p.horario,
    round((greatest(coalesce(p.preco_cliente, 0) - coalesce(p.preco_base, 0), 0)
      * (1 - case when v.indicado_por is not null then coalesce(v.indicacao_pct, 0) else 0 end / 100))::numeric, 2),
    p.data < (now() at time zone 'America/Sao_Paulo')::date, null::date
  from pedidos p left join vendedores v on v.user_id = p.vendedor
  where p.vendedor = auth.uid() and p.status = 'aprovado' and p.comissao_paga is null and p.comissao_comprovante is null
    and coalesce(p.preco_cliente, 0) > coalesce(p.preco_base, 0)
    and not exists (select 1 from realizados x where x.bloqueio_id = p.bloqueio_id and x.aconteceu = false)
  order by 4, 2;
$function$;
revoke all on function public.meu_saldo_v2() from public, anon;
grant execute on function public.meu_saldo_v2() to authenticated;

do $do$
declare f text;
begin
  f := pg_get_functiondef('public.revisao_dados()'::regprocedure);
  if position($q$least((x.pago_em at time zone 'America/Sao_Paulo')::date + 7, p.data - 7)$q$ in f) > 0 then
    f := replace(f, $q$least((x.pago_em at time zone 'America/Sao_Paulo')::date + 7, p.data - 7)$q$, $q$((x.pago_em at time zone 'America/Sao_Paulo')::date + 1)$q$);
    execute f;
  end if;
end $do$;
