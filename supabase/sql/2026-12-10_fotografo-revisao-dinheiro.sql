-- publicar: auto
-- Revisão diária 10/12 (fotógrafo, dinheiro). Idempotente.
-- 1) Fotógrafo de última hora: a diária e o valor ficam os do pedido urgente (aceite). Se o fotógrafo subir a diária depois de aceitar,
--    o pedido continua com o combinado (antes o pagamento lia a diária nova e o repasse sairia do sinal da lancha).
-- 2) Pix do fotógrafo de última hora pago depois de vencer (vaga já solta, talvez vendida): NÃO entra na reserva; fica marcado para devolver
--    e o administrador é avisado (asaas conferirFoto).
-- 3) Pedido urgente só vale dentro da janela de última hora (menos de 5 h antes); fora dela o pedido é ignorado (o fluxo normal serve).

create or replace function public.foto_urgente_pago(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare u public.foto_urgentes; p public.pedidos;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select * into u from public.foto_urgentes where id = p_id for update;
  if u.id is null then return jsonb_build_object('erro', 'urgente'); end if;
  if u.status = 'pago' then return jsonb_build_object('ok', true, 'ja', true); end if;
  -- venceu, recusado ou cancelado antes do dinheiro chegar: a vaga já foi solta. Registra o pagamento para devolver; não põe na reserva
  if u.status <> 'aceito' then
    update public.foto_urgentes set pago_em = coalesce(pago_em, now()) where id = u.id;
    return jsonb_build_object('ok', true, 'aviso', 'devolver', 'status', u.status);
  end if;
  update public.foto_urgentes set status = 'pago', pago_em = coalesce(pago_em, now()) where id = u.id;
  select * into p from public.pedidos where id = u.pedido;
  if p.fotografo is not null then return jsonb_build_object('ok', true, 'aviso', 'ja_tinha'); end if;
  if u.hold_id is not null then update public.fotografo_dias set removido_em = now() where id = u.hold_id and removido_em is null; end if;
  perform set_config('app.foto_urgente', '1', true);
  perform set_config('app.foto_neto', coalesce(u.neto::text, ''), true);
  perform set_config('app.foto_valor', coalesce(u.valor::text, ''), true);
  begin
    update public.pedidos set fotografo = u.fotografo, foto_uso = u.foto_uso, atualizado_em = now() where id = u.pedido;
  exception when others then
    raise warning 'foto_urgente_pago %: %', u.id, sqlerrm;
    perform set_config('app.foto_neto', '', true); perform set_config('app.foto_valor', '', true);
    return jsonb_build_object('ok', true, 'aviso', 'conferir', 'erro_banco', left(sqlerrm, 120));
  end;
  perform set_config('app.foto_neto', '', true); perform set_config('app.foto_valor', '', true);
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.foto_urgente_pago(bigint) from public, anon, authenticated;
grant execute on function public.foto_urgente_pago(bigint) to service_role;

do $$
declare d text; a text;
begin
  -- tg_pedido_fotografo: no caso urgente, o líquido é o do aceite
  d := pg_get_functiondef('public.tg_pedido_fotografo()'::regprocedure);
  if position('app.foto_neto' in d) = 0 then
    a := 'new.fotografo_neto := f.diaria; new.fotografo_pct := f.comissao_pct; new.fotografo_valor := public.fotografo_valor(f.diaria, f.comissao_pct);';
    if position(a in d) = 0 then raise exception 'revisao fotografo: trecho do neto não achado'; end if;
    d := replace(d, a, a || E'\n  if coalesce(current_setting(''app.foto_urgente'', true), '''') = ''1'' and coalesce(current_setting(''app.foto_neto'', true), '''') ~ ''^[0-9]+(\\.[0-9]+)?$'' then new.fotografo_neto := current_setting(''app.foto_neto'', true)::numeric; end if; -- urgente: valor do aceite (revisão 10/12)');
    execute d;
  end if;
  -- tg_pedido_foto_uso: no caso urgente, o valor é o cobrado no Pix do fotógrafo
  d := pg_get_functiondef('public.tg_pedido_foto_uso()'::regprocedure);
  if position('app.foto_valor' in d) = 0 then
    a := '  if tg_op = ''INSERT'' or new.foto_uso is distinct from old.foto_uso then';
    if position(a in d) = 0 then raise exception 'revisao fotografo: trecho do foto_uso não achado'; end if;
    d := replace(d, a, '  if coalesce(current_setting(''app.foto_urgente'', true), '''') = ''1'' and coalesce(current_setting(''app.foto_valor'', true), '''') ~ ''^[0-9]+(\.[0-9]+)?$'' then new.fotografo_valor := current_setting(''app.foto_valor'', true)::numeric; end if; -- urgente: valor pago (revisão 10/12)' || E'\n' || a);
    execute d;
  end if;
  -- tg_pedido_foto_urgente: só dentro da janela de última hora
  d := pg_get_functiondef('public.tg_pedido_foto_urgente()'::regprocedure);
  if position('5 hours' in d) = 0 then
    a := 'if now() > ini - interval ''1 hour'' then return null; end if;';
    if position(a in d) = 0 then raise exception 'revisao fotografo: trecho da janela não achado'; end if;
    d := replace(d, a, a || ' if now() <= ini - interval ''5 hours'' then return null; end if; -- antes disso, contrata direto (revisão 10/12)');
    execute d;
  end if;
end $$;
