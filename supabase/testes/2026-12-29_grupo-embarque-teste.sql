-- Teste (NÃO publicar): roda depois de 2026-12-29_grupo-embarque-golfinho-travado.sql numa cópia do banco. Termina com erro RESULTADO:... de propósito (desfaz tudo).
do $t$
declare op uuid := '8b5681a2-732a-4a0b-93a6-43ea0c7ab4d7'; r jsonb; out text := ''; cid bigint; bid bigint; ra jsonb; x record; d date := date '2027-03-16'; err text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', op, 'role', 'authenticated')::text, true);
  -- A) grupo Seafari + Les Zuzu pelo painel/ponte
  r := public.lancar_grupo_operador('[{"lancha":"seafari","pessoas":8},{"lancha":"les-zuzu","pessoas":8}]'::jsonb, d, 'manha', 'Teste Ficticio', '+5521900000001', null, 'pt');
  out := out || ' A.emb=' || coalesce(r->>'embarque','null');
  for x in select lancha, embarque from consultas where id in (select (jsonb_array_elements_text(r->'ids'))::bigint) loop out := out || ' A.' || x.lancha || '=' || coalesce(x.embarque,'null'); end loop;
  -- A2) MB + Midas tarde com pedido de Porto Veleiro (não é comum): Golfinho
  r := public.lancar_grupo_operador('[{"lancha":"miss-bardot","pessoas":8},{"lancha":"midas","pessoas":8}]'::jsonb, d, 'tarde', 'Teste Ficticio', '+5521900000002', null, 'pt', 'Porto Veleiro (Praia dos Ossos)');
  out := out || ' A2.emb=' || coalesce(r->>'embarque','null');
  -- B) grupo pelo Lucas: Seafari sozinha e depois + Les Zuzu
  cid := public.lancar_pedido_operador('seafari', d + 1, 'manha', 8, 'Teste Ficticio', '+5521900000003', null, 'pt', null, null, 0, null, null, 'teste');
  perform set_config('app.auto_op', '1', true); ra := public._aprovar_consulta(cid, false); perform set_config('app.auto_op', '', true);
  bid := (ra->>'bid')::bigint;
  out := out || ' B.antes=' || (select coalesce(embarque,'null') from anotacoes where bloqueio_id = bid);
  r := public.adicionar_lancha_pre_reserva(bid, 'les-zuzu', 8, null, 'teste');
  for x in select b.lancha, a.embarque, (select string_agg(coalesce(p.embarque,'null'), ',') from pedidos p where p.bloqueio_id = a.bloqueio_id) pe
           from anotacoes a join bloqueios b on b.id = a.bloqueio_id where a.grupo = (r->>'grupo')::uuid loop
    out := out || ' B.' || x.lancha || '=' || coalesce(x.embarque,'null') || '/ped=' || coalesce(x.pe,'-');
  end loop;
  -- C) operador/dono tenta trocar embarque de lancha em grupo: recusa
  begin
    update anotacoes set embarque = 'Cais dos Pescadores (Praia da Armação)' where bloqueio_id = (r->>'bloqueio')::bigint;
    out := out || ' C=PASSOU(ruim)';
  exception when others then out := out || ' C=recusou:' || left(sqlerrm, 40); end;
  -- C2) trocar_embarque_operador (ponte) em grupo
  begin
    ra := public.trocar_embarque_operador(bid, '+5521900000003', 'Cais dos Pescadores', false);
    out := out || ' C2=' || ra::text;
  exception when others then out := out || ' C2=recusou:' || left(sqlerrm, 40); end;
  -- D) fora de grupo continua trocando
  cid := public.lancar_pedido_operador('midas', d + 2, 'manha', 8, 'Teste Ficticio', '+5521900000004', null, 'pt', null, null, 0, null, null, 'teste');
  perform set_config('app.auto_op', '1', true); ra := public._aprovar_consulta(cid, false); perform set_config('app.auto_op', '', true);
  begin
    update anotacoes set embarque = 'Cais dos Pescadores (Praia da Armação)' where bloqueio_id = (ra->>'bid')::bigint;
    out := out || ' D=trocou';
  exception when others then out := out || ' D=recusou(ruim):' || left(sqlerrm, 60); end;
  -- E) servidor (auto_op) troca grupo
  perform set_config('app.auto_op', '1', true);
  update anotacoes set embarque = 'Cais dos Pescadores (Praia da Armação)' where bloqueio_id = bid;
  out := out || ' E=' || (select embarque from anotacoes where bloqueio_id = bid);
  raise exception 'RESULTADO:%', out;
end $t$;
