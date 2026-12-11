-- publicar: auto
-- Rodrigo 2026-12-11 (caso Thais, Les Zuzu 11/12, pedido 199):
-- 1) Pedido do site aprovado (pelo dono no /aprovar/ ou pelo painel em "Liberar sinal") vira pré-reserva na hora, igual ao que o
--    Lucas lança: o horário sai do site e do calendário ("Aguardando sinal"), o pedido ganha pagar_ate pelo prazo padrão e, se o
--    cliente não pagar, vence e solta a lancha sozinho (vencer_pre_pedidos + notificar). Antes só travava depois do sinal pago.
--    O passeio criado é o mesmo que o confirmar_pago criaria ao pagar (valor = o que o cliente paga pela lancha), só que com sinal 0.
-- 2) Véspera: a pré-reserva vence sempre no mesmo dia em que foi lançada (fim do dia), com pelo menos 2 h. Antes, lançada à
--    noite ia para as 8h do dia do passeio. Vale para pré-reservas criadas a partir de 11/12 00:00 UTC (as abertas não encurtam).
-- Mesmo cálculo no painel (login holdEnd), no notificar (prazoFim) e na VPS (painel-worker/lib/prazo-pre.mjs). Idempotente.

create or replace function public._prazo_pre_fim(criado timestamptz, d date)
 returns timestamptz language sql stable set search_path to 'public'
as $$
  with x as (
    select (criado at time zone 'America/Sao_Paulo') as ini_local,
           d - (criado at time zone 'America/Sao_Paulo')::date as dias,
           criado >= timestamptz '2026-12-08 21:00:00+00' as novo
  ), h as (
    select ini_local, dias, novo,
           case when dias >= 7 and not novo then interval '12 hours'
                when dias >= 2 then interval '6 hours'
                when dias = 1 then
                  case when public._epoca(d) in ('baixa', 'media') and public._feriadao(d, '{}'::text[]) is null
                       then interval '3 hours' else interval '2 hours' end
                else interval '1 hour' end as dur
    from x
  ), f as (select ini_local, dias, novo, ini_local + dur as fim_local from h)
  select (case
            -- 6 h (Rodrigo 2026-12-08): cairia entre 23h e 10h -> 22h do mesmo dia, se sobrarem 3 h; senão 10h do dia seguinte (regra de baixo)
            when dias >= 2 and novo and fim_local >= date_trunc('day', ini_local) + interval '23 hours'
                 and date_trunc('day', ini_local) + interval '22 hours' >= ini_local + interval '3 hours'
              then date_trunc('day', ini_local) + interval '22 hours'
            -- 7+ dias entre 08/12 14h e o corte (PR #1458): madrugada vira 22h do mesmo dia, se sobrarem 4 h
            when dias >= 7 and not novo and criado >= timestamptz '2026-12-08 17:00:00+00'
                 and (extract(hour from fim_local) >= 23 or extract(hour from fim_local) < 10)
                 and date_trunc('day', ini_local) + interval '22 hours' >= ini_local + interval '4 hours'
              then date_trunc('day', ini_local) + interval '22 hours'
            -- 2+ dias: nunca entre 23h e 10h (Rodrigo 2026-12-10; antes 9h)
            when dias >= 2 and extract(hour from fim_local) >= 23 then date_trunc('day', fim_local) + interval '1 day 10 hours'
            when dias >= 2 and extract(hour from fim_local) < 10 then date_trunc('day', fim_local) + interval '10 hours'
            -- véspera (Rodrigo 2026-12-11, caso Thais/Les Zuzu): vence SEMPRE no mesmo dia em que foi lançada, nunca no dia do passeio,
            -- mas com pelo menos 2 h de prazo (lançada 23h50 vence 1h50). Lançada de madrugada não vence antes das 8h.
            when dias = 1 and criado >= timestamptz '2026-12-11 00:00:00+00' then
              greatest(least(case when extract(hour from fim_local) < 8 and fim_local::date = ini_local::date
                                  then date_trunc('day', fim_local) + interval '8 hours' else fim_local end,
                             date_trunc('day', ini_local) + interval '23 hours 59 minutes'),
                       ini_local + interval '2 hours')
            -- véspera antes de 11/12 (caso pedido 77, 2026-11-19): ia para as 8h do dia do passeio
            when dias = 1 and extract(hour from fim_local) >= 23 then date_trunc('day', fim_local) + interval '1 day 8 hours'
            when dias = 1 and extract(hour from fim_local) < 8 then date_trunc('day', fim_local) + interval '8 hours'
            else fim_local end) at time zone 'America/Sao_Paulo'
  from f
$$;
grant execute on function public._prazo_pre_fim(timestamptz, date) to service_role;

-- passeio (pré-reserva) do pedido do site aprovado. Só o servidor chama (dentro de dono_aprovar e liberar_sinal).
create or replace function public._pre_reserva_do_pedido(pid bigint)
 returns bigint language plpgsql security definer set search_path to 'public'
as $$
declare p public.pedidos%rowtype; c public.clientes%rowtype; bid bigint; tot numeric; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  select * into p from public.pedidos where id = pid for update;
  if p.id is null or p.status <> 'pendente' or p.bloqueio_id is not null or p.data < hoje then return p.bloqueio_id; end if;
  perform pg_advisory_xact_lock(hashtext('vaga:' || p.lancha || ':' || p.data::text));
  if exists (select 1 from public.bloqueios b where b.lancha = p.lancha and b.data = p.data and b.revenda is null and public.choca_horario(b.horario, p.horario))
     or public._choca_janela(p.lancha, p.data, p.horario, p.hora_ini, p.hora_fim, null)
     or exists (select 1 from public.pedidos o where o.id <> pid and o.lancha = p.lancha and o.data = p.data and o.status = 'aprovado' and public.choca_horario(o.horario, p.horario))
     or exists (select 1 from public.manutencoes m where m.lancha = p.lancha and p.data between m.de and m.ate) then
    raise exception 'OCUPADO: esse horário já está ocupado na lancha' using errcode = 'P0001';
  end if;
  select * into c from public.clientes where user_id = p.cliente;
  -- igual ao confirmar_pago: valor do passeio = o que o cliente paga pela lancha (cupom já descontado)
  tot := nullif(coalesce(p.preco_cliente, p.preco_base), 0);
  if tot is null then tot := nullif(public._valor_na_data(p.lancha, p.data, p.horario, false), 0); end if;
  if tot is not null and coalesce(p.cupom_valor, 0) > 0 then tot := tot - p.cupom_valor; end if;
  if not (tot > 0) then raise exception 'sem valor para a pré-reserva' using errcode = 'P0001'; end if;
  perform set_config('app.auto_op', '1', true);
  perform set_config('app.segunda_pre_ok', '1', true); -- o pedido do site já passou pelas travas do site; aprovar não pode falhar por isso
  insert into public.bloqueios (lancha, data, horario) values (p.lancha, p.data, p.horario) returning id into bid;
  -- wa_convite_em/aviso_wa_em: o link de pagamento já sai pelo dono-aprovacao/painel (paypal-checkout); a VPS não manda convite repetido
  insert into public.anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, embarque, cliente_conta, hora_ini, hora_fim, wa_convite_em, aviso_wa_em)
    values (bid, 'buzios', c.nome, c.whatsapp, p.pessoas, tot, 0, p.embarque, p.cliente, p.hora_ini, p.hora_fim, now(), now());
  update public.pedidos set bloqueio_id = bid, pagar_ate = public._prazo_pre_fim(now(), p.data), atualizado_em = now() where id = pid;
  perform set_config('app.segunda_pre_ok', '', true);
  perform set_config('app.auto_op', '', true);
  return bid;
end $$;
revoke all on function public._pre_reserva_do_pedido(bigint) from public, anon, authenticated;
grant execute on function public._pre_reserva_do_pedido(bigint) to service_role;

-- dono aprova pedido do site: além de liberar o sinal, cria a pré-reserva (horário ocupado por outra reserva = não aprova)
create or replace function public.dono_aprovar(tok uuid)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare a public.aprovacoes_dono%rowtype; c public.consultas%rowtype; p public.pedidos%rowtype; r jsonb;
        v numeric; vt numeric; cid bigint; tx text; cli text; hoje date := (now() at time zone 'America/Sao_Paulo')::date; bid bigint;
begin
  select * into a from public.aprovacoes_dono where token = tok for update;
  if a.id is null then return jsonb_build_object('estado', 'invalido'); end if;
  if not exists (select 1 from public.donos d where d.user_id = a.dono and d.lancha = a.lancha) then return jsonb_build_object('estado', 'invalido'); end if;
  -- pedido do site: libera o sinal no próprio pedido (mesmo caminho da Miss Bardot, que libera sozinha)
  if a.consulta_id is null and a.pedido_id is not null then
    select * into p from public.pedidos where id = a.pedido_id for update;
    if p.id is null or p.status <> 'pendente' or p.sinal_liberado_em is not null or p.bloqueio_id is not null or p.data < hoje then
      return public.dono_aprovacao_ver(tok);
    end if;
    v := nullif(coalesce(p.preco_cliente, p.preco_base), 0);
    if v is null then v := public._valor_na_data(p.lancha, p.data, p.horario, false); end if;
    v := round(greatest(coalesce(v, 0) - coalesce(p.cupom_valor, 0), 0) / 2, 2); -- cupom sai do total (2026-11-25)
    if not (v > 0) then return jsonb_build_object('estado', 'erro', 'msg', 'sem valor na data'); end if;
    -- pré-reserva igual à do Lucas (Rodrigo 2026-12-11): guarda o horário até o prazo padrão
    begin
      bid := public._pre_reserva_do_pedido(p.id);
    exception when others then
      return jsonb_build_object('estado', 'erro', 'msg', case when sqlerrm like 'OCUPADO%' then 'Esse horário já foi ocupado por outra reserva.' else sqlerrm end);
    end;
    vt := v + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0) + coalesce(p.pesca_valor, 0);
    update public.pedidos set sinal_valor = v, sinal_liberado_em = now(), atualizado_em = now() where id = p.id;
    insert into public.conversas(tipo, cliente) values ('suporte', p.cliente) on conflict (cliente) where tipo = 'suporte' do nothing;
    select id into cid from public.conversas where tipo = 'suporte' and cliente = p.cliente;
    tx := format('Boa notícia: a lancha está disponível! Para confirmar a sua reserva, pague %s de R$ %s no botão "Pagar o sinal" (Pix ou cartão). Assim que o pagamento cair, a reserva se confirma automaticamente.',
                 case when coalesce(p.jetski_valor, 0) > 0 and coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o jetski e o fotógrafo' when coalesce(p.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' when coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o fotógrafo' else 'o sinal' end,
                 translate(to_char(vt, 'FM999,999,990.00'), ',.', '.,'));
    insert into public.mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'sinal:' || vt::text, p.id);
    update public.mensagens set texto = split_part(texto, ' Agora vamos conferir', 1) where pedido = p.id and sistema like 'pedido:%';
    update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), anexo_liberado = true, encerrada_em = null where id = cid;
    update public.aprovacoes_dono set resposta = 'aprovou', respondido_em = now() where id = a.id;
    select nome into cli from public.clientes where user_id = p.cliente;
    return jsonb_build_object('estado', 'aprovou', 'pedido', p.id, 'lancha', p.lancha, 'data', p.data, 'horario', p.horario,
      'hora_ini', p.hora_ini, 'hora_fim', p.hora_fim, 'cliente', cli, 'vendedor', p.vendedor, 'sinal', vt, 'bid', bid);
  end if;
  select * into c from public.consultas where id = a.consulta_id for update;
  if c.id is null or c.recusada_em is not null or c.data < hoje then
    return public.dono_aprovacao_ver(tok);
  end if;
  begin
    perform set_config('app.auto_op', '1', true);
    r := public._aprovar_consulta(c.id, false);
    perform set_config('app.auto_op', '', true);
  exception when others then
    return jsonb_build_object('estado', 'erro', 'msg', sqlerrm);
  end;
  -- igual à reserva automática: a pré-reserva fica no nome de quem lançou (Lucas ou vendedor)
  update public.bloqueios set criado_por = c.criado_por where id = (r->>'bid')::bigint and criado_por is null;
  update public.aprovacoes_dono set resposta = 'aprovou', respondido_em = now() where id = a.id;
  return r || jsonb_build_object('estado', 'aprovou', 'consulta', c.id, 'lancha', c.lancha, 'data', c.data, 'horario', c.horario,
    'cliente', c.nome, 'criado_por', c.criado_por, 'vendedor', c.vendedor);
end $function$;
grant execute on function public.dono_aprovar(uuid) to service_role;

-- painel "Liberar sinal" num pedido do site: também cria a pré-reserva (pedido que já tem pré-reserva só troca o valor do sinal)
create or replace function public.liberar_sinal(pid bigint, valor numeric)
 returns bigint language plpgsql security definer set search_path to 'public'
as $function$
declare p pedidos%rowtype; cid bigint; mid bigint; tx text; v numeric := round(coalesce(valor,0), 2); vt numeric;
begin
  if not public.e_admin() then raise exception 'Sem acesso'; end if;
  select * into p from pedidos where id = pid;
  if p.id is null or p.status <> 'pendente' then raise exception 'Pedido não está pendente'; end if;
  if not (v > 0) then raise exception 'VALOR'; end if;
  -- pré-reserva igual à do Lucas (Rodrigo 2026-12-11); horário ocupado = erro na tela, nada muda
  if p.bloqueio_id is null and p.data >= (now() at time zone 'America/Sao_Paulo')::date then
    begin
      perform public._pre_reserva_do_pedido(pid);
    exception when others then
      raise exception '%', case when sqlerrm like 'OCUPADO%' then 'Esse horário já está ocupado por outra reserva nessa lancha' else sqlerrm end;
    end;
  end if;
  vt := v + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0) + coalesce(p.pesca_valor, 0);
  update pedidos set sinal_valor = v, sinal_liberado_em = coalesce(sinal_liberado_em, now()), atualizado_em = now() where id = pid;
  insert into conversas(tipo, cliente) values ('suporte', p.cliente) on conflict (cliente) where tipo = 'suporte' do nothing;
  select id into cid from conversas where tipo = 'suporte' and cliente = p.cliente;
  tx := format('Boa notícia: a lancha está disponível! Para confirmar a sua reserva, pague %s de R$ %s pelo Pix (CNPJ 32.154.099/0001-72, Búzios Lanchas) e anexe o comprovante aqui no chat, no botão de anexo.',
               case when coalesce(p.jetski_valor, 0) > 0 and coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o jetski e o fotógrafo' when coalesce(p.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' when coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o fotógrafo' else 'o sinal' end,
               translate(to_char(vt, 'FM999,999,990.00'), ',.', '.,'));
  insert into mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'sinal:' || vt::text, pid) returning id into mid;
  update conversas set ultima_em = now(), ultima_msg = left(tx, 80), anexo_liberado = true, encerrada_em = null where id = cid;
  return mid;
end $function$;
grant execute on function public.liberar_sinal(bigint, numeric) to authenticated, service_role;

-- tela /aprovar/ do pedido do site: mostra o prazo da pré-reserva (antes 'sem_prazo'); vencida sem sinal = lancha livre de novo
create or replace function public.dono_aprovacao_ver(tok uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare a public.aprovacoes_dono%rowtype; c public.consultas%rowtype; p public.pedidos%rowtype; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        est text; nm text; neto numeric; tot numeric; sin numeric; emb numeric; ant numeric; cli text;
        bq record; extra jsonb := '{}'::jsonb; pg boolean; bc timestamptz;
begin
  select * into a from public.aprovacoes_dono where token = tok;
  if a.id is null then return jsonb_build_object('estado', 'invalido'); end if;
  select nome into nm from public.lanchas where slug = a.lancha;
  -- pedido feito pelo cliente no site (sem consulta)
  if a.consulta_id is null and a.pedido_id is not null then
    select * into p from public.pedidos where id = a.pedido_id;
    if p.id is null then est := 'resolvida';
    elsif p.status = 'cancelado' and a.resposta = 'aprovou' and p.motivo = 'sinal' then est := 'resolvida'; -- aprovado, mas o cliente não pagou no prazo
    elsif p.status in ('recusado', 'cancelado') then est := 'recusada';
    elsif p.status = 'aprovado' or p.sinal_liberado_em is not null or p.bloqueio_id is not null then est := 'aprovada';
    elsif p.data < hoje then est := 'vencida';
    else est := 'pendente';
    end if;
    if p.id is not null then
      select nome into cli from public.clientes where user_id = p.cliente;
      begin neto := public.preco_neto_tabela(p.lancha, p.data, p.horario); exception when others then neto := null; end;
      tot := nullif(coalesce(p.preco_cliente, p.preco_base), 0);
      if tot is null then begin tot := public._valor_na_data(p.lancha, p.data, p.horario, false); exception when others then tot := null; end; end if;
      tot := tot - coalesce(p.cupom_valor, 0);
      neto := neto - least(greatest(coalesce(p.cupom_dono, 0), 0), greatest(coalesce(p.cupom_valor, 0), 0));
      if tot > 0 and neto > 0 then
        sin := coalesce(nullif(p.sinal_valor, 0), round(tot / 2));
        emb := greatest(tot - sin, 0);
        ant := neto - emb;
      end if;
      pg := p.status = 'aprovado' or p.comprovante_em is not null
            or exists (select 1 from public.anotacoes n where n.bloqueio_id = p.bloqueio_id and (coalesce(n.sinal, 0) > 0 or n.comprovante_em is not null));
      select b.criado_em into bc from public.bloqueios b where b.id = p.bloqueio_id;
      if est = 'resolvida' and p.data >= hoje then
        extra := jsonb_build_object('liberada', true);
      elsif bc is not null then
        extra := jsonb_build_object('pago', pg) || case when pg then '{}'::jsonb else jsonb_build_object('pago_ate', public._prazo_pre_fim(bc, p.data)) end;
      elsif est = 'pendente' then
        extra := jsonb_build_object('pago', pg, 'segura_h', round(extract(epoch from public._prazo_pre(p.data)) / 3600.0, 1),
                                    'segura_ate', public._prazo_pre_fim(now(), p.data));
      else
        extra := jsonb_build_object('sem_prazo', true, 'pago', pg); -- aprovado antes de 11/12/2026 (sem pré-reserva)
      end if;
    end if;
    return jsonb_build_object('estado', est, 'resposta', a.resposta, 'lancha', coalesce(nm, a.lancha), 'data', a.data, 'horario', a.horario,
      'hora_ini', p.hora_ini, 'hora_fim', p.hora_fim, 'pessoas', p.pessoas, 'cliente', nullif(split_part(coalesce(cli, ''), ' ', 1), ''),
      'neto', neto, 'antecipado', ant, 'embarque', emb, 'pedido', a.pedido_id) || extra;
  end if;
  select * into c from public.consultas where id = a.consulta_id;
  if c.id is null then
    -- a consulta vira pré-reserva ao ser aprovada: acha a pré-reserva (mesma lancha, data, horário e telefone do cliente)
    select b.id, b.criado_em, b.data, n.hora_ini, n.hora_fim, n.pessoas, n.cliente,
           (coalesce(n.sinal, 0) > 0 or n.comprovante_em is not null) as pago
      into bq
      from public.bloqueios b join public.anotacoes n on n.bloqueio_id = b.id
     where b.lancha = a.lancha and b.data = a.data and public.choca_horario(b.horario, a.horario)
       and right(regexp_replace(coalesce(n.telefone, ''), '\D', '', 'g'), 8) = a.tel_fim
     order by b.criado_em desc limit 1;
    if bq.id is not null then
      est := 'aprovada';
      extra := jsonb_build_object('pago', bq.pago, 'hora_ini', bq.hora_ini, 'hora_fim', bq.hora_fim, 'pessoas', bq.pessoas,
                                  'cliente', nullif(split_part(coalesce(bq.cliente, ''), ' ', 1), ''))
            || case when bq.pago then '{}'::jsonb else jsonb_build_object('pago_ate', public._prazo_pre_fim(bq.criado_em, bq.data)) end;
    else
      est := 'resolvida';
      -- o dono aprovou e a pré-reserva sumiu antes do passeio: o cliente não pagou (ou desistiu) e a lancha está livre de novo
      if a.resposta = 'aprovou' and a.data >= hoje then extra := jsonb_build_object('liberada', true); end if;
    end if;
  elsif c.recusada_em is not null then est := 'recusada';
  elsif c.data < hoje then est := 'vencida';
  else est := 'pendente';
  end if;
  if c.id is not null then
    neto := c.neto_garantido;
    if neto is null then begin neto := public.preco_neto_tabela(c.lancha, c.data, c.horario); exception when others then neto := null; end; end if;
    tot := c.valor;
    if tot is null then begin tot := public.preco_tabela(c.lancha, c.data, c.horario); exception when others then tot := null; end; end if;
    if tot > 0 and neto > 0 then
      sin := coalesce(nullif(c.sinal, 0), round(tot / 2));
      emb := greatest(tot - sin, 0);
      ant := neto - emb;
    end if;
  end if;
  return jsonb_build_object('estado', est, 'resposta', a.resposta, 'lancha', coalesce(nm, a.lancha), 'data', a.data, 'horario', a.horario,
    'hora_ini', c.hora_ini, 'hora_fim', c.hora_fim, 'pessoas', c.pessoas, 'cliente', nullif(split_part(coalesce(c.nome, ''), ' ', 1), ''),
    'neto', neto, 'antecipado', ant, 'embarque', emb)
    || jsonb_strip_nulls(extra)
    || case when est = 'pendente' then jsonb_build_object(
         'segura_h', round(extract(epoch from public._prazo_pre(c.data)) / 3600.0, 1),
         'segura_ate', public._prazo_pre_fim(now(), c.data)) else '{}'::jsonb end;
end $function$;
grant execute on function public.dono_aprovacao_ver(uuid) to service_role;
