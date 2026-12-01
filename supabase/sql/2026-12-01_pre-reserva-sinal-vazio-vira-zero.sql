-- publicar: auto
-- 01/12/2026 (caso Afonso, Miss Bardot 02/12, bloqueio 390): a reserva da Búzios foi gravada com sinal NULO em vez de 0.
-- Com sinal nulo ela não conta como pré-reserva: o envio automático do link pelo número oficial (que procura sinal = 0)
-- não pega, e o painel mostra os botões de passeio fechado (cobrança por Pix CNPJ / PayPal) em vez de
-- "Mandar o link de pagamento". Regra: reserva da Búzios com valor e sem sinal informado = pré-reserva (sinal 0),
-- a mesma que o painel já aplica para o administrador desde 28/10. Só na criação. Idempotente.
create or replace function public._pre_reserva_sinal_zero()
returns trigger language plpgsql as $$
begin
  if new.origem = 'buzios' and coalesce(new.valor, 0) > 0 and new.sinal is null then
    new.sinal := 0;
  end if;
  return new;
end $$;
revoke all on function public._pre_reserva_sinal_zero() from public, anon, authenticated;
drop trigger if exists a_00_pre_reserva_sinal_zero on public.anotacoes;
create trigger a_00_pre_reserva_sinal_zero before insert on public.anotacoes
  for each row execute function public._pre_reserva_sinal_zero();
select 'ok' as pre_reserva_sinal_zero;
