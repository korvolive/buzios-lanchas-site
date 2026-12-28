-- publicar: auto
-- Hora extra 20% mais barata em TODAS as lanchas (Rodrigo 28/12/2026: "faz igual a Miss Bardot, 20% de desconto na hora extra.
-- Eu já falei com os donos"). Antes (regra de 18/12) só a Miss Bardot tinha o desconto; nas parceiras a hora extra era o valor
-- do turno dividido pelas horas do turno.
-- Agora: hora a mais = (valor do turno / horas do turno) x 0,8, para o cliente E para o líquido do dono (a Búzios mantém o mesmo %).
-- Ex.: turno 4h R$ 2.000 -> 5h R$ 2.400, 6h R$ 2.800. Neto 4h R$ 1.500 -> 5h R$ 1.800.
-- Reservas já lançadas não mudam: o trigger da agenda só refaz o líquido quando ele ainda é o automático calculado pela regra atual.
-- create or replace mantém as permissões das funções.

create or replace function public._preco_horas_cliente(l text, h text, hi text, hf text, base numeric)
returns numeric language plpgsql immutable set search_path to 'public' as $$
declare hs numeric;
begin
  if base is null or base <= 0 or h not in ('manha', 'tarde') or hi is null or hf is null
     or public._hm_min(hi) is null or public._hm_min(hf) is null then return base; end if;
  hs := (public._hm_min(hf) - public._hm_min(hi)) / 60.0;
  if hs <= 4 then return base; end if;
  return round(base * (4 + (hs - 4) * 0.8) / 4 / 10) * 10;  -- hora extra 20% mais barata em todas as lanchas (Rodrigo 28/12)
end $$;

create or replace function public._neto_hora_extra(l text, d date, h text, hi text, hf text, v numeric)
returns numeric language plpgsql stable security definer set search_path to 'public' as $$
declare hs numeric; slot numeric; n numeric;
begin
  if l is null or l = 'miss-bardot' or hi is null or hf is null or not (public._hora_ok(hi) and public._hora_ok(hf)) then return null; end if;
  hs := extract(epoch from (hf::time - hi::time)) / 3600;
  slot := case when h in ('manha', 'tarde') then 4 when h = 'dia' then 7 else null end;
  if slot is null or hs <= slot + 0.01 then return null; end if;
  n := public.preco_neto_tabela(l, d, h);
  if not (n > 0) then return null; end if;
  return round(n * (slot + (hs - slot) * 0.8) / slot);  -- hora extra do dono também 20% mais barata (Rodrigo 28/12, donos de acordo)
end $$;

revoke all on function public._preco_horas_cliente(text, text, text, text, numeric) from public, anon, authenticated;
grant execute on function public._preco_horas_cliente(text, text, text, text, numeric) to service_role;
revoke execute on function public._neto_hora_extra(text, date, text, text, text, numeric) from public, anon, authenticated;
grant execute on function public._neto_hora_extra(text, date, text, text, text, numeric) to service_role;
