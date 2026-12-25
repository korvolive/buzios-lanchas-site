-- publicar: auto
-- Overbooking de última hora (Rodrigo 25/12/2026): "o Lucas está tentando vender um horário e o dono acabou vendendo, marcou.
-- Foi coisa de segundos. Tem que ter essa proteção." Idempotente. Só age no horário que foi ocupado; nada muda no resto.
--
-- 1) a0_bloqueio_sem_choque: o banco recusa marcar um horário por cima de outro da mesma lancha no mesmo dia
--    (ex.: "Dia todo" em cima de uma manhã já marcada). Antes só a tela conferia; tela aberta desde antes deixava passar.
--    Mesmo horário exato continua com a trava que já existia (índice único; o "ignore-duplicates" do app segue igual).
--    Revenda fica de fora, como em todo o resto. Usa a mesma trava (advisory lock) do confirmar_pago e do pp_vaga.
-- 2) zz_vaga_tomada_cobranca (bloqueios e manutencoes): quando um horário é marcado e algum cliente tem Pix ou cartão
--    aberto para esse horário sem a data segura na agenda, chama na hora a função asaas (acao vaga_tomada), que cancela a
--    cobrança no Asaas (o QR do Pix deixa de valer) e avisa o administrador. O robô de 10 em 10 min confere de novo.
-- 3) vaga_tomada(pid) e cobrancas_vaga_tomada(lancha): mesmas condições do confirmar_pago (se o Pix caísse agora, daria "ocupada").

create or replace function public.tg_bloqueio_sem_choque()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.revenda is not null then return new; end if;
  if tg_op = 'UPDATE' and new.lancha is not distinct from old.lancha and new.data is not distinct from old.data
     and new.horario is not distinct from old.horario then return new; end if;
  perform pg_advisory_xact_lock(hashtext('vaga:' || new.lancha || ':' || new.data::text));
  if exists (select 1 from public.bloqueios b
              where b.lancha = new.lancha and b.data = new.data and b.id is distinct from new.id and b.revenda is null
                and b.horario <> new.horario and public.choca_horario(b.horario, new.horario)) then
    raise exception 'Esse horário já está ocupado nessa lancha' using errcode = '23P01';
  end if;
  return new;
end $$;

drop trigger if exists a0_bloqueio_sem_choque on public.bloqueios;
create trigger a0_bloqueio_sem_choque before insert or update of lancha, data, horario on public.bloqueios
  for each row execute function public.tg_bloqueio_sem_choque();

-- se o Pix desse pedido caísse agora, o confirmar_pago recusaria (horário tomado)?
create or replace function public.vaga_tomada(pid bigint)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select coalesce((
    select exists (select 1 from public.bloqueios b where b.lancha = p.lancha and b.data = p.data and b.revenda is null
                     and b.id is distinct from p.bloqueio_id and public.choca_horario(b.horario, p.horario))
        or public._choca_janela(p.lancha, p.data, p.horario, p.hora_ini, p.hora_fim, p.bloqueio_id)
        or exists (select 1 from public.pedidos o where o.id <> p.id and o.lancha = p.lancha and o.data = p.data
                     and o.status = 'aprovado' and public.choca_horario(o.horario, p.horario))
        or exists (select 1 from public.manutencoes m where m.lancha = p.lancha and p.data between m.de and m.ate)
      from public.pedidos p where p.id = pid and p.status = 'pendente'), false)
$$;

-- pedidos pendentes com cobrança aberta (Asaas ou QR estático do Asaas) cujo horário foi tomado
create or replace function public.cobrancas_vaga_tomada(p_lancha text default null)
returns table(pedido bigint) language sql stable security definer set search_path to 'public' as $$
  select p.id from public.pedidos p
   where p.status = 'pendente' and (p_lancha is null or p.lancha = p_lancha)
     and p.data >= (now() at time zone 'America/Sao_Paulo')::date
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
                      and (exists (select 1 from public.pagamentos_asaas a where a.pedido = p.id and a.pago_em is null)
                           or exists (select 1 from public.pix_estatico e where e.pedido = p.id and e.pago_asaas is null))) into achou;
  else
    select exists (select 1 from public.pedidos p
                    where p.lancha = new.lancha and p.data between new.de and new.ate and p.status = 'pendente'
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

drop trigger if exists zz_vaga_tomada_cobranca on public.bloqueios;
create trigger zz_vaga_tomada_cobranca after insert or update of lancha, data, horario on public.bloqueios
  for each row execute function public.tg_vaga_tomada_cobranca();
drop trigger if exists zz_vaga_tomada_cobranca on public.manutencoes;
create trigger zz_vaga_tomada_cobranca after insert or update of de, ate on public.manutencoes
  for each row execute function public.tg_vaga_tomada_cobranca();

revoke all on function public.tg_bloqueio_sem_choque() from public, anon, authenticated;
revoke all on function public.tg_vaga_tomada_cobranca() from public, anon, authenticated;
revoke all on function public.vaga_tomada(bigint) from public, anon, authenticated;
revoke all on function public.cobrancas_vaga_tomada(text) from public, anon, authenticated;
grant execute on function public.vaga_tomada(bigint) to service_role;
grant execute on function public.cobrancas_vaga_tomada(text) to service_role;
