-- publicar: auto
-- Alta de dezembro começa no sábado entre 16 e 22/12 (Rodrigo 2026-12-10: "Deixa isso meio que automático").
--   Regra calculada: primeiro sábado a partir de 16/12. 2026 = 19/12, 2027 = 18/12, 2028 = 16/12, 2029 = 22/12, 2030 = 21/12.
--   Antes disso dezembro é média. Resto igual: alta jan/fev; média mar/abr/nov; baixa mai a out;
--   Réveillon (27/12 a 05/01) e Carnaval (sexta a terça) continuam por cima da alta.
-- Igual a seasonBase() em index.html e login/index.html, catalogo/precos e catalogo-core.mjs. Idempotente.
-- Desfazer: voltar a linha da alta para (m = 12 and dd >= 15) (supabase/sql/2026-11-18_julho-na-baixa.sql).
CREATE OR REPLACE FUNCTION public._epoca(d date)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
declare m int := extract(month from d)::int; md text := to_char(d, 'MM-DD'); p date := public._pascoa(extract(year from d)::int);
  d16 date := make_date(extract(year from d)::int, 12, 16);
  ini_alta date := d16 + ((6 - extract(isodow from d16)::int + 7) % 7);  -- primeiro sábado a partir de 16/12
begin
  if md >= '12-27' or md <= '01-05' or (d >= p - 51 and d <= p - 47) then return 'reveillon'; end if;
  if m in (1,2) or (m = 12 and d >= ini_alta) then return 'alta'; end if;
  if m in (3,4,11,12) then return 'media'; end if;
  return 'baixa';
end $function$;
