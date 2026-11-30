-- publicar: auto
-- Rodrigo 30/11: o administrador pode pôr 0% de comissão no vendedor ou parceiro (alguns preferem só um desconto
-- maior para o cliente). Antes o mínimo era 1% (tela, banco e cálculo do preço).
-- Com 0%: o cliente paga a tabela (parceiro: tabela - desconto do 1º passeio), a comissão do pedido fica R$ 0
-- e nenhum repasse/transferência do Asaas é feito (o repasse já pula comissão <= 0).
-- O vendedor continua ligado ao cliente (vínculo de 24 meses), só sem comissão.
-- Troca só o mínimo nas funções que já existem (pega a definição atual e substitui). Idempotente.

alter table public.vendedores drop constraint if exists vendedores_teto_pct_check;
alter table public.vendedores add constraint vendedores_teto_pct_check check (teto_pct >= 0 and teto_pct <= 100);

do $do$
declare r record; f text; g text;
begin
  for r in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('definir_pct_vendedor', '_preco_vendedor', 'pedido_vendedor') loop
    f := pg_get_functiondef(r.oid);
    -- definir_pct_vendedor: aceita 0
    g := replace(f, 'if p < 1 or p > 10 then raise exception ''A %% vai de 1 a 10''; end if;',
                    'if p < 0 or p > 10 then raise exception ''A %% vai de 0 a 10''; end if;');
    -- _preco_vendedor e pedido_vendedor: piso da % passa de 1 para 0 (vazio continua 5% parceiro / 1% vendedor)
    g := replace(g, 'least(greatest(coalesce(v.teto_pct, 5), 1), 10)', 'least(greatest(coalesce(v.teto_pct, 5), 0), 10)');
    g := replace(g, 'least(greatest(coalesce(v.teto_pct, 1), 1), 10)', 'least(greatest(coalesce(v.teto_pct, 1), 0), 10)');
    g := replace(g, 'least(greatest(v.teto_pct, 1), 10)', 'least(greatest(coalesce(v.teto_pct, 1), 0), 10)');
    if g <> f then execute g; end if;
  end loop;
end
$do$;
