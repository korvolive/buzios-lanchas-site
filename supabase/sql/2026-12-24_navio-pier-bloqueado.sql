-- publicar: auto
-- Rodrigo 2026-12-24: píer com navio no dia fica BLOQUEADO. Ninguém (administrador, dono, vendedor, marinheiro) consegue trocar
-- o embarque de um passeio para o Píer do Centro ou o Porto Veleiro numa data com navio nesse píer. O painel já mostra o píer em
-- vermelho ("Navio nesse dia: bloqueado") e não deixa escolher; isto é a mesma trava no banco, para qualquer caminho.
-- Os outros píeres seguem livres. Reserva antiga que já estava no píer (antes da escala) pode ser salva sem mudar o local.
-- Venda nova continua indo sozinha para o Golfinho (gatilho a1_embarque_excecao). Idempotente.

create or replace function public.tg_embarque_navio_bloqueio()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare b record; pr text;
begin
  if new.embarque is not distinct from old.embarque then return new; end if;
  pr := public._pier_navio(new.embarque);
  if pr is null then return new; end if;
  select x.lancha, x.data into b from public.bloqueios x where x.id = new.bloqueio_id;
  if b.lancha is null or public._embarque_navio(b.lancha, b.data, new.embarque) is not distinct from new.embarque then return new; end if;
  raise exception 'Tem navio no % nesse dia: esse local está bloqueado. Escolha outro local de embarque.',
    case pr when 'centro' then 'Píer do Centro' else 'Porto Veleiro' end
    using errcode = 'P0001';
end $function$;
revoke all on function public.tg_embarque_navio_bloqueio() from public, anon, authenticated;

drop trigger if exists a2_embarque_navio_bloqueio on public.anotacoes;
create trigger a2_embarque_navio_bloqueio before update of embarque on public.anotacoes
  for each row execute function public.tg_embarque_navio_bloqueio();
