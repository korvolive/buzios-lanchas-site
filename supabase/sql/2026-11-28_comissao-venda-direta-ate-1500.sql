-- publicar: auto
-- Rodrigo 28/11: na venda direta do vendedor ("Fazer uma venda" / link do vendedor para um cliente) a comissão em R$
-- passa a ir até R$ 1.500 (antes R$ 1.000). Continua no máximo 30% do valor de tabela. Motivo: Réveillon tem valores altos.
-- Troca só o teto nas funções que já existem (pega a definição atual e substitui). Idempotente.
create or replace function public._teto_comissao_manual(v numeric)
returns numeric language sql immutable as $$ select least(1500, round(coalesce(v, 0) * 30 / 100)) $$;
revoke all on function public._teto_comissao_manual(numeric) from public, anon;

do $do$
declare r record; f text; g text;
begin
  for r in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('oferta_vendedor', 'lancar_pedido_vendedor', 'pedido_vendedor') loop
    f := pg_get_functiondef(r.oid);
    g := replace(f, 'else pr := 1000; end if;', 'else pr := 1500; end if;');
    g := replace(g, 'R$ 1.000', 'R$ 1.500');
    if g <> f then execute g; end if;
  end loop;
end
$do$;
