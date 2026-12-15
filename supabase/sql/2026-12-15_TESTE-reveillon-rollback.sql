-- TESTE (não publicar): pedido fictício na conta "Rodrigo Vilhena Teste", tudo desfeito pelo raise no fim.
do $teste$
declare r text := ''; t numeric; pid bigint; x record; vend uuid := 'df7c5ab4-ad13-47e9-b2ec-4164c58e0991'; cli uuid := 'a82d0149-8041-4a18-8928-b7c4267fb99e';
begin
  t := public._valor_na_data('miss-bardot', '2027-01-01', 'tarde', false);
  insert into public.pedidos(cliente, lancha, data, horario, pessoas, status, vendedor, vendedor_cod, acrescimo_pct, preco_base, preco_cliente)
    values (cli, 'miss-bardot', '2027-01-01', 'tarde', 15, 'pendente', vend, 'DANIEL450', 5, t, t * 1.05) returning id into pid;
  select * into x from public.pedidos where id = pid;
  r := r || 'V1(01/01) lib=' || (x.sinal_liberado_em is not null) || ' vend=' || coalesce(x.vendedor::text,'-') || ' base=' || coalesce(x.preco_base::text,'-') || ' cli=' || coalesce(x.preco_cliente::text,'-') || ' bz=' || coalesce(x.bz_pct::text,'-') || ' blq=' || coalesce(x.bloqueio_id::text,'-') || ' of=' || coalesce(x.oferta::text,'-') || ' dp=' || coalesce(x.desc_parceiro::text,'-') || ' choca=' || public._choca_janela('miss-bardot','2027-01-01','tarde',x.hora_ini,x.hora_fim,null) || ' | ';
  delete from public.pedidos where id = pid;
  t := public._valor_na_data('miss-bardot', '2027-01-05', 'tarde', false);
  r := r || 'tab=' || t || ' epoca=' || public._epoca('2027-01-05') || ' | ';
  insert into public.pedidos(cliente, lancha, data, horario, pessoas, status) values (cli, 'miss-bardot', '2027-01-05', 'tarde', 10, 'pendente') returning id into pid;
  select sinal_valor, sinal_liberado_em is not null lib, bloqueio_id into x from public.pedidos where id = pid;
  r := r || 'site: lib=' || x.lib || ' sinal=' || coalesce(x.sinal_valor::text,'-') || ' pre=' || coalesce(x.bloqueio_id::text,'-') || ' | ';
  delete from public.bloqueios where id = x.bloqueio_id; delete from public.pedidos where id = pid;
  insert into public.pedidos(cliente, lancha, data, horario, pessoas, status, vendedor, vendedor_cod, acrescimo_pct, preco_base, preco_cliente)
    values (cli, 'miss-bardot', '2027-01-05', 'tarde', 15, 'pendente', vend, 'DANIEL450', 5, t, t * 1.05) returning id into pid;
  select sinal_valor, sinal_liberado_em is not null lib, bloqueio_id into x from public.pedidos where id = pid;
  r := r || 'choca05=' || public._choca_janela('miss-bardot','2027-01-05','tarde',null,null,null) || ' vendedor tabela: lib=' || x.lib || ' sinal=' || coalesce(x.sinal_valor::text,'-') || ' pre=' || coalesce(x.bloqueio_id::text,'-') || ' | ';
  delete from public.bloqueios where id = x.bloqueio_id; delete from public.pedidos where id = pid;
  insert into public.pedidos(cliente, lancha, data, horario, pessoas, status, vendedor, vendedor_cod, acrescimo_pct, preco_base, preco_cliente)
    values (cli, 'miss-bardot', '2027-01-05', 'tarde', 15, 'pendente', vend, 'DANIEL450', 5, t - 500, (t - 500) * 1.05) returning id into pid;
  select sinal_liberado_em is not null lib into x from public.pedidos where id = pid;
  r := r || 'vendedor abaixo da tabela: lib=' || x.lib || ' | ';
  select sinal_liberado_em is not null lib into x from public.pedidos where id = 293;
  r := r || 'pedido293 lib=' || x.lib;
  raise exception 'RESULTADO(rollback): %', r;
end $teste$;
