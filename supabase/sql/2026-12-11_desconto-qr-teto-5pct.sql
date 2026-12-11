-- publicar: auto
-- Rodrigo 2026-12-11 (3ª decisão): o desconto fixo do QR é R$ 50 ou 5% do passeio, o que for MENOR
-- (protege a Búzios nos passeios abaixo de R$ 1.000). Regra antiga em % (GAIA130/OSEUCLUBE, 10%) não muda.
-- Comissão do vendedor continua saindo da parte da Búzios (_parc_bz_total). Idempotente.

create or replace function public._desc_parceiro(l text, d date, h text, tb numeric, pct numeric, valor numeric)
 returns numeric
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare nt numeric; q numeric;
begin
  if not (tb > 0) then return 0; end if;
  if valor is not null then
    q := least(round(greatest(valor, 0)), round(tb * 5 / 100));  -- R$ fixo, no máximo 5% do passeio (Rodrigo 2026-12-11)
  else
    q := round(tb * greatest(coalesce(pct, 0), 0) / 100);        -- regra antiga em %
  end if;
  if not (q > 0) then return 0; end if;
  if not exists (select 1 from public.donos o where o.lancha = l) then
    return least(q, tb);                                         -- lancha da Búzios: tudo é comissão da Búzios
  end if;
  nt := public.preco_neto_tabela(l, d, h);
  if not (nt > 0) or nt >= tb then return 0; end if;             -- sem comissão da Búzios: sem desconto
  return least(q, tb - nt);                                      -- nunca passa da parte da Búzios (dono intacto)
end $function$;
revoke all on function public._desc_parceiro(text, date, text, numeric, numeric, numeric) from public, anon, authenticated;
grant execute on function public._desc_parceiro(text, date, text, numeric, numeric, numeric) to service_role;
