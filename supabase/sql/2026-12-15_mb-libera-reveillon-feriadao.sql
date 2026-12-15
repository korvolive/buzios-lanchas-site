-- publicar: auto
-- Rodrigo 2026-12-15: a Miss Bardot libera o sinal sozinha em QUALQUER data, Réveillon e feriadão incluídos, quando o preço
-- confere com a tabela no servidor (igual ao Lucas; venda de vendedor do mesmo jeito). A exceção de Réveillon/feriadão vinha
-- do primeiro SQL (07/11, cautela do Claude, sem pedido dele) e travou o pedido 293 (vendedor, 02/01/2027).
-- Só tira essas 3 linhas da função que está no ar (o resto fica igual). O gatilho é só AFTER INSERT: pedidos já existentes
-- não mudam. Idempotente: se as linhas já saíram, não faz nada.
do $$
declare g text; n text;
  trecho text := E'  if public._epoca(new.data) = ''reveillon'' or public._feriadao(new.data, (select sem_feriados from public.precos where lancha = new.lancha)) is not null then\n    return new;\n  end if;\n';
begin
  g := pg_get_functiondef('public.mb_libera_sinal_sozinho()'::regprocedure);
  g := replace(g, E'\r\n', E'\n');
  if position('''reveillon''' in g) = 0 then
    raise notice 'mb_libera_sinal_sozinho já libera Réveillon/feriadão';
    return;
  end if;
  n := replace(g, trecho, '');
  if n = g then
    raise exception 'trecho do Réveillon não encontrado em mb_libera_sinal_sozinho; nada mudou';
  end if;
  execute n;
end $$;


-- Cliente que troca a data na página de pagamento (±7 dias) para Réveillon/feriadão na Miss Bardot também não volta mais
-- para aprovação manual: só lancha parceira espera o dono, como em qualquer outra data.
do $$
declare g text; n text;
  velho text := E'ok_dono := not public.lancha_auto(p.lancha) or public._epoca(d) = ''reveillon''\n             or public._feriadao(d, (select sem_feriados from public.precos where lancha = p.lancha)) is not null;';
begin
  g := replace(pg_get_functiondef('public.cliente_alterar_pedido'::regproc), E'\r\n', E'\n');
  if position(velho in g) = 0 then
    raise notice 'cliente_alterar_pedido já sem a exceção do Réveillon';
    return;
  end if;
  n := replace(g, velho, 'ok_dono := not public.lancha_auto(p.lancha);');
  execute n;
end $$;
