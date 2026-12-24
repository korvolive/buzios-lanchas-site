-- publicar: auto
-- Revisão do sistema de navios (Rodrigo 2026-12-24: "revisa todo esse sistema para ver se está tudo 100%").
-- 1) Pedido ligado a reserva ficava com o local antigo quando o embarque da reserva mudava (ex.: as reservas trocadas hoje para o
--    Golfinho continuavam com "Porto Veleiro"/"Píer do Centro" no pedido, que aparece na página de pagamento/recibo).
--    Agora o pedido acompanha a reserva sempre que o embarque da reserva muda, e as de hoje são acertadas uma vez.
-- 2) Mudar a data (ou a lancha) de um passeio para um dia com navio no píer dele era o único caminho que ainda punha alguém
--    num píer bloqueado. Agora é recusado com a mensagem clara; troca-se o embarque antes (o cliente é avisado pelo fluxo normal).
-- Idempotente.

-- 1) pedido acompanha o embarque da reserva
create or replace function public.tg_embarque_pedido_segue()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if new.embarque is distinct from old.embarque and new.embarque is not null then
    begin
      update public.pedidos set embarque = new.embarque
       where bloqueio_id = new.bloqueio_id and status <> 'cancelado' and embarque is distinct from new.embarque;
    exception when others then
      raise warning 'embarque do pedido não acompanhou a reserva %: %', new.bloqueio_id, sqlerrm; -- nunca trava a troca da reserva
    end;
  end if;
  return null;
end $function$;
revoke all on function public.tg_embarque_pedido_segue() from public, anon, authenticated;
drop trigger if exists z_embarque_pedido_segue on public.anotacoes;
create trigger z_embarque_pedido_segue after update of embarque on public.anotacoes
  for each row execute function public.tg_embarque_pedido_segue();

-- acerto único: pedidos de passeios futuros com local diferente da reserva por causa da troca para o Golfinho
do $$ declare r record; begin
  for r in select p.id, a.embarque from public.pedidos p join public.anotacoes a on a.bloqueio_id = p.bloqueio_id join public.bloqueios b on b.id = p.bloqueio_id
            where b.data >= (now() at time zone 'America/Sao_Paulo')::date and p.status <> 'cancelado' and a.embarque ~* 'golfinho'
              and p.embarque is distinct from a.embarque and public._pier_navio(p.embarque) is not null loop
    begin update public.pedidos set embarque = r.embarque where id = r.id;
    exception when others then raise warning 'pedido %: %', r.id, sqlerrm; end;
  end loop;
end $$;

-- 2) data/lancha nova com navio no píer do passeio: recusa
create or replace function public.tg_bloqueio_navio()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare emb text; pr text;
begin
  if new.data is not distinct from old.data and new.lancha is not distinct from old.lancha then return new; end if;
  select a.embarque into emb from public.anotacoes a where a.bloqueio_id = new.id;
  pr := public._pier_navio(emb);
  if pr is null or public._embarque_navio(new.lancha, new.data, emb) is not distinct from emb then return new; end if;
  raise exception 'Tem navio no % em %: esse local está bloqueado nesse dia. Troque o local de embarque do passeio antes de mudar a data.',
    case pr when 'centro' then 'Píer do Centro' else 'Porto Veleiro' end, to_char(new.data, 'DD/MM/YYYY')
    using errcode = 'P0001';
end $function$;
revoke all on function public.tg_bloqueio_navio() from public, anon, authenticated;
drop trigger if exists a2_bloqueio_navio on public.bloqueios;
create trigger a2_bloqueio_navio before update of data, lancha on public.bloqueios
  for each row execute function public.tg_bloqueio_navio();

-- Conferir: nada pode sobrar em píer com navio
select count(*) pedidos_diferentes from public.pedidos p join public.anotacoes a on a.bloqueio_id = p.bloqueio_id join public.bloqueios b on b.id = p.bloqueio_id
 where b.data >= current_date and p.status <> 'cancelado' and p.embarque is distinct from a.embarque and public._pier_navio(p.embarque) is not null;
