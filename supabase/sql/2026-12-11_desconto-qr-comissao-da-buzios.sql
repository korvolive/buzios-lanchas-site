-- publicar: auto
-- Rodrigo 2026-12-11 (2ª decisão): no 1º passeio pelo QR / link com desconto, o cliente paga a TABELA MENOS O DESCONTO
-- (R$ 50, ou 10% em GAIA130/OSEUCLUBE). A comissão do vendedor sai da parte da Búzios, não é mais somada ao preço do cliente.
-- Antes: cliente = tabela - desconto + comissão (com R$ 50 ficava acima da tabela).
-- Dono intacto: a Búzios absorve desconto + comissão até a parte dela; se a parte não der, o resto da comissão volta a ser paga
-- pelo cliente (nunca sai do dono).
-- pedidos.desc_parceiro passa a guardar o total que sai da parte da Búzios (desconto + comissão absorvida), mantendo
-- preco_base + desc_parceiro = tabela (conta usada no painel e no mb_libera_sinal_sozinho). Comissão = preco_cliente - preco_base.
-- Idempotente.

create or replace function public._parc_bz_total(l text, d date, h text, tb numeric, pct numeric, valor numeric, com numeric)
 returns numeric
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare q numeric; nt numeric; bz numeric;
begin
  if not (tb > 0) then return 0; end if;
  q := public._desc_parceiro(l, d, h, tb, pct, valor);              -- desconto do cliente (já limitado à parte da Búzios)
  if not exists (select 1 from public.donos o where o.lancha = l) then
    bz := tb;                                                       -- lancha da Búzios: tudo é da Búzios
  else
    nt := public.preco_neto_tabela(l, d, h);
    bz := case when nt > 0 and nt < tb then tb - nt else 0 end;
  end if;
  return q + least(greatest(coalesce(com, 0), 0), greatest(bz - q, 0));
end $function$;
revoke all on function public._parc_bz_total(text, date, text, numeric, numeric, numeric, numeric) from public, anon, authenticated;
grant execute on function public._parc_bz_total(text, date, text, numeric, numeric, numeric, numeric) to service_role;

do $$
declare s text; n text;
begin
  s := pg_get_functiondef('public.pedido_vendedor()'::regprocedure);
  if position('_parc_bz_total' in s) = 0 then
    n := replace(s,
'        dp := public._desc_parceiro(new.lancha, new.data, new.horario, tb, v.desc_pct, v.desc_valor);
        new.preco_base := tb - dp;
        new.preco_cliente := new.preco_base + round(tb * least(greatest(coalesce(v.teto_pct, 5), 0), 10) / 100);',
'        -- (Rodrigo 2026-12-11) cliente paga tabela - desconto; a comissão (rd) sai da parte da Búzios, sem tocar no dono
        rd := round(tb * least(greatest(coalesce(v.teto_pct, 5), 0), 10) / 100);
        dp := public._parc_bz_total(new.lancha, new.data, new.horario, tb, v.desc_pct, v.desc_valor, rd);
        new.preco_base := tb - dp;
        new.preco_cliente := new.preco_base + rd;');
    if n = s then raise exception 'pedido_vendedor: trecho do 1º passeio não encontrado'; end if;
    execute n;
  end if;
  s := pg_get_functiondef('public._preco_vendedor(uuid, text, date, text)'::regprocedure);
  if position('_parc_bz_total' in s) = 0 then
    n := replace(s,
'    dp := public._desc_parceiro(l, d, h, tab, v.desc_pct, v.desc_valor);
    base := tab - dp; preco := base + com;',
'    dp := public._parc_bz_total(l, d, h, tab, v.desc_pct, v.desc_valor, com);  -- (2026-12-11) comissão sai da Búzios
    base := tab - dp; preco := base + com; dp := greatest(tab - preco, 0);      -- desconto = quanto o cliente paga abaixo da tabela');
    if n = s then raise exception '_preco_vendedor: trecho do parceiro não encontrado'; end if;
    execute n;
  end if;
end $$;
