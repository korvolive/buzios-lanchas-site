-- publicar: auto
-- Revenda (Rodrigo 24/12/2026): a data fica à venda até o próprio dia do passeio, não mais até 2 dias antes.
-- Se ninguém comprar, a revenda vira "expirada" no fim do dia do passeio e o cliente continua com o crédito (igual antes).
-- No dia do passeio a venda já fecha sozinha pelas regras normais de reserva (mesmo dia fecha 1 h antes da saída).
-- Mesma assinatura: create or replace mantém as permissões (authenticated, service_role). Idempotente.
create or replace function public.virar_credito_revenda(bid bigint, ate date, v numeric default null::numeric)
 returns bigint
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b public.bloqueios; a public.anotacoes; cid bigint; pid bigint; c public.creditos;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not public.e_admin() then raise exception 'Só o administrador coloca a data à venda'; end if;
  select * into b from public.bloqueios where id = bid;
  select * into a from public.anotacoes where bloqueio_id = bid;
  if b.id is null or a.bloqueio_id is null then raise exception 'Passeio não encontrado'; end if;
  if b.data < hoje + 7 then raise exception 'A revenda só vale com pelo menos 7 dias até o passeio'; end if;
  if a.grupo is not null then raise exception 'Passeio de grupo não entra na revenda'; end if;
  select p.id into pid from public.pedidos p where p.bloqueio_id = bid and p.status = 'aprovado' order by p.id desc limit 1;
  perform set_config('app.credito_revenda', '1', true);
  cid := public.virar_credito(bid, ate, v);  -- confere sinal pago, origem Búzios, apaga o passeio e cancela o pedido
  perform set_config('app.credito_revenda', '', true);
  select * into c from public.creditos where id = cid;
  update public.pedidos set motivo = 'revenda' where id = pid;
  insert into public.revendas (credito_id, bloqueio_orig, pedido_orig, lancha, data, horario, valor, marcada_por, ate)
  values (cid, bid, pid, b.lancha, b.data, b.horario, c.valor, auth.uid(),
          (b.data::timestamp + time '23:59:59') at time zone 'America/Sao_Paulo');
  return cid;
end $function$;

-- revendas já à venda: passam a valer até o fim do dia do passeio
update public.revendas
   set ate = (data::timestamp + time '23:59:59') at time zone 'America/Sao_Paulo'
 where status = 'ativa'
   and ate < (data::timestamp + time '23:59:59') at time zone 'America/Sao_Paulo';
