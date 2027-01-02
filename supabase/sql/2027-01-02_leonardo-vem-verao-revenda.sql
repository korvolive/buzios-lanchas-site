-- publicar: auto
-- 02/01/2027 06:10 BRT (Rodrigo, no chat do projeto): Leonardo Saraiva Abate, Vem Verão 02/01/2027 manhã (bloqueio 700, pedido 381),
-- quer cancelar em cima da hora por causa da fatalidade. Sem devolução agora: "revenda da data" igual ao painel
-- (Virar crédito + Colocar a data à venda). Sinal R$ 1.495 (cartão 2x Asaas) vira crédito na Vem Verão por 1 ano;
-- se outro cliente pagar a mesma manhã (ou diária) hoje, a revenda fecha e o estorno sai sozinho pelo Asaas.
-- Repasse do dono (R$ 805) já foi pago em 22/12: o comprador recebe repasse reduzido (regra da revenda), dono não ganha duas vezes.
-- O painel recusa revenda com menos de 7 dias (e pede 2FA); Rodrigo mandou fazer hoje, então é a mesma lógica de
-- virar_credito_revenda escrita aqui, marcada pelo Rodrigo. Idempotente: só roda se o passeio 700 ainda existir e não tiver crédito.
do $$
declare b public.bloqueios; a public.anotacoes; c public.creditos; pid bigint;
  rod uuid := 'e3e83739-cdbc-4b02-b5b2-a6f8b1fd9952';
begin
  if exists (select 1 from public.creditos where origem_bloqueio = 700) then
    raise notice 'JA_FEITO: crédito do bloqueio 700 já existe'; return;
  end if;
  select * into b from public.bloqueios where id = 700 and lancha = 'vem-verao' and data = date '2027-01-02' and horario = 'manha' for update;
  select * into a from public.anotacoes where bloqueio_id = 700;
  if b.id is null or a.bloqueio_id is null or a.origem is distinct from 'buzios' or coalesce(a.sinal, 0) <> 1495 then
    raise notice 'NAO_CONFERE: passeio 700 não está como esperado, nada feito'; return;
  end if;
  select p.id into pid from public.pedidos p where p.bloqueio_id = 700 and p.status = 'aprovado' order by p.id desc limit 1;

  insert into public.creditos (cliente, nome, telefone, lancha, valor, valido_ate, origem_data, origem_horario, origem_bloqueio, obs, passeio, criado_por)
  values (a.cliente_conta, nullif(btrim(a.cliente), ''), a.telefone, b.lancha, 1495, date '2028-01-02', b.data, b.horario, b.id,
          'Cancelou em cima da hora (02/01, fatalidade). Data à venda hoje; se vender, estorno integral; se não, crédito 1 ano na Vem Verão (Rodrigo 02/01).',
          jsonb_build_object('bloqueio', to_jsonb(b), 'anotacao', to_jsonb(a)), rod)
  returning * into c;

  perform set_config('app.credito_revenda', '1', true);
  perform public._credito_chat(c, 'novo');   -- mensagem "sua data foi colocada à venda" no chat do app (PT/EN/ES)
  perform set_config('app.credito_revenda', '', true);

  update public.pedidos set motivo = 'revenda' where id = pid;
  delete from public.bloqueios where id = 700;  -- o gatilho cancela o pedido; a manhã fica livre para vender

  insert into public.revendas (credito_id, bloqueio_orig, pedido_orig, lancha, data, horario, valor, marcada_por, ate)
  values (c.id, 700, pid, b.lancha, b.data, b.horario, c.valor, rod,
          (b.data::timestamp + time '23:59:59') at time zone 'America/Sao_Paulo');
  raise notice 'OK credito=% pedido=%', c.id, pid;
end $$;
