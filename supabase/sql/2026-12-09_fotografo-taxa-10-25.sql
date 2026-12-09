-- publicar: auto
-- Taxa da Búzios Lanchas no fotógrafo (Rodrigo 2026-12-09): 10% se o cliente deixar usar as fotos, 25% se for exclusivo
-- (antes 15% e 30%). O fotógrafo continua recebendo a diária inteira. Vale para pedidos novos; os já feitos guardam o valor.
-- Idempotente.

create or replace function public.fotografo_valor(diaria numeric, pct integer)
returns numeric language sql immutable set search_path = public as $$
  select case when diaria is null or diaria <= 0 then null
    else diaria + round(diaria * 10 / 100.0 / 10) * 10 end
$$;

create or replace function public.fotografo_valor_x(diaria numeric, pct integer default null)
returns numeric language sql immutable set search_path = public as $$
  select case when diaria is null or diaria <= 0 then null
    else diaria + round(diaria * 25 / 100.0 / 10) * 10 end
$$;

-- percentuais guardados no pedido
do $$
declare d text := pg_get_functiondef('public.tg_pedido_foto_uso()'::regprocedure);
begin
  d := replace(d, 'new.fotografo_pct := 30;', 'new.fotografo_pct := 25;');
  d := replace(d, 'new.fotografo_pct := 15;', 'new.fotografo_pct := 10;');
  d := replace(d, '15% com uso das fotos, 30% exclusivo', '10% com uso das fotos, 25% exclusivo');
  execute d;
end $$;
