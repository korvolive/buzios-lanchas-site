-- publicar: auto
-- Rodrigo 24/12/2026 (pedido 355, MB 25/12): a última troca de embarque vale em tudo.
-- 1) agenda -> pedido já existe (z_embarque_pedido_segue, PR 1787).
-- 2) NOVO: pedido -> agenda (troca feita só no pedido também acerta a reserva).
-- 3) Acerta reservas futuras em que agenda e pedido não batem (a agenda é a última troca).
-- Não manda mensagem para ninguém. Idempotente.

create or replace function public.tg_embarque_agenda_segue()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.embarque is distinct from old.embarque and new.embarque is not null
     and new.bloqueio_id is not null and new.status <> 'cancelado' then
    begin
      update public.anotacoes set embarque = new.embarque
       where bloqueio_id = new.bloqueio_id and embarque is distinct from new.embarque;
    exception when others then
      raise warning 'embarque da reserva não acompanhou o pedido %: %', new.id, sqlerrm; -- nunca trava o pedido
    end;
  end if;
  return null;
end $$;
revoke all on function public.tg_embarque_agenda_segue() from public, anon, authenticated;

drop trigger if exists z_embarque_agenda_segue on public.pedidos;
create trigger z_embarque_agenda_segue after update of embarque on public.pedidos
  for each row execute function public.tg_embarque_agenda_segue();

do $$
declare r record;
begin
  for r in
    select p.id, a.embarque
      from public.pedidos p
      join public.bloqueios b on b.id = p.bloqueio_id
      join public.anotacoes a on a.bloqueio_id = p.bloqueio_id
     where b.data >= (now() at time zone 'America/Sao_Paulo')::date
       and p.status <> 'cancelado'
       and a.embarque is not null
       and public._embarque_nome(p.embarque) is distinct from public._embarque_nome(a.embarque)
  loop
    begin
      update public.pedidos set embarque = r.embarque where id = r.id;
    exception when others then
      raise warning 'pedido % não acertado: %', r.id, sqlerrm;
    end;
  end loop;
end $$;
