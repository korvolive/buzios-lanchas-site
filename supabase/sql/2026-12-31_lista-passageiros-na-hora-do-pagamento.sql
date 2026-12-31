-- publicar: auto
-- Rodrigo 31/12 (Spartana hoje, cliente pagou e o pedido da lista só sairia na rodada de 15 min):
-- assim que o sinal de uma reserva Búzios cai, chama a rodada da lista de passageiros na hora.
-- A rodada é idempotente (pedida_em), então chamar a mais não duplica mensagem.
create or replace function public.lista_passageiros_ao_pagar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.origem = 'buzios' and coalesce(new.sinal, 0) > 0
     and (tg_op = 'INSERT' or coalesce(old.sinal, 0) = 0) then
    perform net.http_post(
      url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/passageiros',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-chave', (select chave from public.resgate_config where id = 1)),
      body := '{"acao":"rodada"}'::jsonb,
      timeout_milliseconds := 60000);
  end if;
  return new;
exception when others then
  return new; -- nunca travar o pagamento por causa da lista
end $$;
revoke all on function public.lista_passageiros_ao_pagar() from public, anon, authenticated;

drop trigger if exists zz_lista_passageiros_ao_pagar on public.anotacoes;
create trigger zz_lista_passageiros_ao_pagar
  after insert or update of sinal on public.anotacoes
  for each row execute function public.lista_passageiros_ao_pagar();
