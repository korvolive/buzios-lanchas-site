-- publicar: auto
-- Correção 02/01/2027 (PR de kits de pesca do Lucas): tg_pedido_pesca_lancado punha os kits máximos da lancha em todo pedido da
-- Seafari sem kits (anotação sem kits => k nulo; "not (k > 0)" ficava nulo e não saía; least(null, 5, pessoas) = 5).
-- Já aplicada à mão no mesmo dia, antes de qualquer pedido real ser afetado (conferido: nenhum pedido com pesca_kits). Idempotente.
create or replace function public.tg_pedido_pesca_lancado()
returns trigger language plpgsql set search_path to 'public' as $$
declare k int; c record;
begin
  if new.bloqueio_id is null or coalesce(new.pesca_kits, 0) > 0 or current_user in ('authenticated', 'anon') then return new; end if;
  select n.pesca_kits into k from public.anotacoes n where n.bloqueio_id = new.bloqueio_id;
  if coalesce(k, 0) <= 0 then return new; end if;
  c := public.pesca_cfg(new.lancha);
  if c.kits is null then return new; end if;
  new.pesca_kits := least(k, c.kits, coalesce(new.pessoas, k));
  return new;
end $$;
revoke all on function public.tg_pedido_pesca_lancado() from public, anon, authenticated;
