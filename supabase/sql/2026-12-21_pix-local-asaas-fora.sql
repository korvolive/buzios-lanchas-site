-- publicar: auto
-- Plano B do Pix (Rodrigo 21/12/2026, Asaas fora do ar): quando a /pagar não consegue falar com o Asaas, o cliente recebe um Pix
-- copia e cola montado pelo servidor na chave CNPJ da Búzios (pix_estatico com qr_id 'local-…'). O Pix só é registrado quando o
-- Asaas voltar; para a pré-reserva não vencer enquanto isso, ela fica segurada por até 3 horas depois que esse Pix foi gerado.
-- Mesma função de antes, com uma condição a mais. create or replace mantém as permissões (service_role).
create or replace function public.vencer_pre_pedidos()
 returns table(id bigint, cliente uuid, lancha text, data date, horario text)
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare r record; cid bigint;
begin
  for r in select p.id, p.cliente, p.lancha, p.data, p.horario from public.pedidos p
             join public.bloqueios b on b.id = p.bloqueio_id join public.anotacoes a on a.bloqueio_id = b.id
            where p.status = 'pendente' and a.valor > 0 and coalesce(a.sinal, 0) = 0
              and public._prazo_pre_fim(b.criado_em, b.data) < now() and p.comprovante_em is null
              and not exists (select 1 from public.pagamentos_pp g where g.pedido = p.id and (g.pago_em is not null or g.captura is not null))
              and not exists (select 1 from public.pagamentos_asaas x where x.pedido = p.id)
              and not exists (select 1 from public.pix_estatico e where e.pedido = p.id and e.qr_id like 'local-%'
                                and e.pago_asaas is null and e.criado_em > now() - interval '3 hours')
              and not (a.grupo is not null and exists (select 1 from public.anotacoes a2 join public.pedidos p2 on p2.bloqueio_id = a2.bloqueio_id
                        where a2.grupo = a.grupo and p2.status = 'pendente' and (p2.comprovante_em is not null or a2.comprovante_em is not null
                          or exists (select 1 from public.pagamentos_pp g2 where g2.pedido = p2.id and (g2.pago_em is not null or g2.captura is not null))
                          or exists (select 1 from public.pagamentos_asaas x2 where x2.pedido = p2.id))))
            for update of p loop
    if (select x.status from public.pedidos x where x.id = r.id) <> 'pendente' then continue; end if; -- já saiu junto com o grupo
    update public.pedidos set status = 'cancelado', motivo = 'sinal', bloqueio_id = null, atualizado_em = now() where pedidos.id = r.id;
    select c.id into cid from public.conversas c where c.tipo = 'suporte' and c.cliente = r.cliente;
    if cid is not null then
      insert into public.mensagens(conversa, autor, texto, sistema, pedido)
        values (cid, null, case when r.lancha = 'miss-bardot' then 'O prazo para pagar o sinal terminou, e a lancha voltou a ficar disponível para outras pessoas. Você ainda tem interesse? Se quiser, mandamos um link novo. É só responder aqui.' else 'O prazo para pagar o sinal terminou, e a lancha voltou a ficar disponível para outras pessoas. Você ainda tem interesse? Se quiser, liberamos um novo prazo curto, de '
          || case when r.data <= (now() at time zone 'America/Sao_Paulo')::date then '40 minutos'
                  when r.data = (now() at time zone 'America/Sao_Paulo')::date + 1 then '1 hora' else '2 horas' end
          || ', para o pagamento. É só responder aqui.' end, 'venceu:0', r.id);
      update public.conversas set ultima_em = now(), ultima_msg = 'O prazo para pagar o sinal terminou. Você ainda tem interesse?', encerrada_em = null where conversas.id = cid;
    end if;
    id := r.id; cliente := r.cliente; lancha := r.lancha; data := r.data; horario := r.horario; return next;
  end loop;
end $function$;
revoke all on function public.vencer_pre_pedidos() from public, anon, authenticated;
grant execute on function public.vencer_pre_pedidos() to service_role;
