-- publicar: auto
-- Revisão do 2026-12-25_vaga-tomada-cancela-pix.sql (Rodrigo pediu revisão completa, 25/12/2026). Idempotente.
-- O cancelamento automático do Pix vale só para pedido SEM pré-reserva viva na agenda (o mesmo caso em que o confirmar_pago
-- recusaria). Pré-reserva já segura a data para o cliente e o confirmar_pago confirma sem conferir de novo: o Pix dela nunca
-- deve ser cancelado por esta rotina, nem por um choque de horas reais mal calculado. Grupo (sempre com pré-reserva) fica de fora.

-- pedidos pendentes com cobrança aberta (Asaas ou QR estático do Asaas) cujo horário foi tomado
create or replace function public.cobrancas_vaga_tomada(p_lancha text default null)
returns table(pedido bigint) language sql stable security definer set search_path to 'public' as $$
  select p.id from public.pedidos p
   where p.status = 'pendente' and (p_lancha is null or p.lancha = p_lancha)
     and p.data >= (now() at time zone 'America/Sao_Paulo')::date
     and not exists (select 1 from public.bloqueios b where b.id = p.bloqueio_id)
     and (exists (select 1 from public.pagamentos_asaas a where a.pedido = p.id and a.pago_em is null)
          or exists (select 1 from public.pix_estatico e where e.pedido = p.id and e.pago_asaas is null and e.qr_id not like 'local-%'))
     and public.vaga_tomada(p.id)
   order by p.id limit 50
$$;

create or replace function public.tg_vaga_tomada_cobranca()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare ch text; achou boolean;
begin
  if tg_table_name = 'bloqueios' then
    if new.revenda is not null then return null; end if;
    if tg_op = 'UPDATE' and new.lancha is not distinct from old.lancha and new.data is not distinct from old.data
       and new.horario is not distinct from old.horario then return null; end if;
    select exists (select 1 from public.pedidos p
                    where p.lancha = new.lancha and p.data = new.data and p.status = 'pendente'
                      and p.bloqueio_id is distinct from new.id and public.choca_horario(p.horario, new.horario)
                      and not exists (select 1 from public.bloqueios b where b.id = p.bloqueio_id)
                      and (exists (select 1 from public.pagamentos_asaas a where a.pedido = p.id and a.pago_em is null)
                           or exists (select 1 from public.pix_estatico e where e.pedido = p.id and e.pago_asaas is null))) into achou;
  else
    select exists (select 1 from public.pedidos p
                    where p.lancha = new.lancha and p.data between new.de and new.ate and p.status = 'pendente'
                      and not exists (select 1 from public.bloqueios b where b.id = p.bloqueio_id)
                      and (exists (select 1 from public.pagamentos_asaas a where a.pedido = p.id and a.pago_em is null)
                           or exists (select 1 from public.pix_estatico e where e.pedido = p.id and e.pago_asaas is null))) into achou;
  end if;
  if not achou then return null; end if;
  select chave into ch from public.resgate_config where id = 1;
  if ch is null then return null; end if;
  -- pg_net só envia depois do commit: a função já enxerga o horário marcado. Falha aqui nunca impede marcar o horário.
  begin
    perform net.http_post(url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/asaas',
      headers := jsonb_build_object('content-type', 'application/json', 'x-chave', ch),
      body := jsonb_build_object('acao', 'vaga_tomada', 'lancha', new.lancha), timeout_milliseconds := 60000);
  exception when others then raise warning 'vaga_tomada %: %', new.lancha, sqlerrm;
  end;
  return null;
end $$;

revoke all on function public.tg_vaga_tomada_cobranca() from public, anon, authenticated;
revoke all on function public.cobrancas_vaga_tomada(text) from public, anon, authenticated;
grant execute on function public.cobrancas_vaga_tomada(text) to service_role;
