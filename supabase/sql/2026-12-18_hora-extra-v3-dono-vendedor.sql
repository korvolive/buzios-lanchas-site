-- publicar: auto
-- 2026-12-18 v3 da hora extra (revisão ponta a ponta, Rodrigo: "Já revisou todo esse sistema novo aí, da hora extra, para não ter erro?").
-- Depende da v2 (PR 1608: public._neto_hora_extra). Três lugares ainda usavam só o neto do turno (4h/7h):
--  1) dono_aprovacao_ver: a tela "Ver e aprovar" do dono mostrava o líquido de 4h num passeio de 5h (agora neto proporcional às horas);
--  2) _consulta_ref_vendedor e 3) _ligar_passeio: o teto da comissão do vendedor era valor - neto do turno, então a comissão podia comer
--     a hora extra do dono; agora o teto usa o neto com hora extra (neto_dono da reserva, ou o proporcional às horas).
-- Fora isso, as funções são cópia exata das que estão no ar em 18/12 (pg_get_functiondef). Idempotente (create or replace).

CREATE OR REPLACE FUNCTION public.dono_aprovacao_ver(tok uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
      begin neto := coalesce(public._neto_hora_extra(p.lancha, p.data, p.horario, p.hora_ini, p.hora_fim, null), public.preco_neto_tabela(p.lancha, p.data, p.horario)); exception when others then neto := null; end;  -- 18/12: dono vê o líquido com a hora extra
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
    if neto is null then begin neto := coalesce(public._neto_hora_extra(c.lancha, c.data, c.horario, c.hora_ini, c.hora_fim, null), public.preco_neto_tabela(c.lancha, c.data, c.horario)); exception when others then neto := null; end; end if;  -- 18/12: com hora extra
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

CREATE OR REPLACE FUNCTION public._consulta_ref_vendedor()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare rv uuid; pv jsonb; hh text; hs numeric; nt numeric; com numeric; dig text;
begin
  if new.criado_por is null or new.vendedor is not null or new.recusada_em is not null then return new; end if;
  if not exists (select 1 from public.papeis_painel where user_id = new.criado_por and papel = 'operador') then return new; end if;
  dig := right(regexp_replace(coalesce(new.telefone, ''), '\D', '', 'g'), 10);
  if length(dig) < 8 then return new; end if;
  rv := public._vendedor_do_tel(new.telefone);  -- (2026-12-11) conta ligada, lead do link/ref ou ref do WhatsApp, 24 meses
  if rv is null then return new; end if;
  hh := new.horario;
  if hh in ('manha', 'tarde') and new.hora_ini is not null and new.hora_fim is not null then
    hs := extract(epoch from (new.hora_fim::time - new.hora_ini::time)) / 3600;
    if hs > 0 and hs <= 3 and public.preco_tabela(new.lancha, new.data, '3h') > 0 then hh := '3h'; end if;
  end if;
  pv := public._preco_vinculo(rv, public._primeiro_com(rv, new.telefone), new.lancha, new.data, hh);
  if pv is null then return new; end if;
  com := (pv->>'comissao')::numeric;
  if new.valor is not null then  -- valor negociado abaixo: a comissão nunca entra no líquido do dono
    nt := case when new.lancha <> 'miss-bardot' then coalesce(public._neto_hora_extra(new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim, new.valor), public.preco_neto_tabela(new.lancha, new.data, hh)) end;  -- 18/12: hora extra do dono não vira comissão do vendedor  -- Miss Bardot: tudo é da Búzios
    com := least(com, greatest(new.valor - coalesce(nt, 0), 0));
  end if;
  insert into public.consultas_ref (consulta_id, vendedor, comissao) values (new.id, rv, round(com))
    on conflict (consulta_id) do update set vendedor = excluded.vendedor, comissao = excluded.comissao;
  return new;
exception when others then
  return new;  -- nunca impede um lançamento
end $function$;

CREATE OR REPLACE FUNCTION public._ligar_passeio(bid bigint, uid uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b record; n record; nm text; adm boolean := public.e_admin(); pb numeric; sv numeric; tg numeric; pid bigint; cid bigint; tx text; ate timestamptz;
        princ bigint; nl int; m record; bc timestamptz; cup bigint; vu uuid; vc numeric; vcod text; hh text; pv jsonb; nt numeric; hs numeric; vtab numeric;
begin
  select * into b from public.bloqueios where id = bid;
  select * into n from public.anotacoes where bloqueio_id = bid;
  select preco_base into pb from public.passeio_preco_base where bloqueio_id = bid;
  if not adm and n.cliente_conta is not null and n.cliente_conta <> uid then return; end if;
  select nullif(btrim(nome), '') into nm from public.clientes where user_id = uid;
  -- a reserva fica sempre com o nome que o cliente passou no WhatsApp (escrito pelo Lucas ou pela equipe); o nome da conta só
  -- entra quando a reserva está sem nome. Conta com nome que não é de pessoa (ex.: "Acesso E-mail") passa a usar o da reserva
  if public._nome_suspeito(nm) and not public._nome_suspeito(n.cliente) then
    update public.clientes set nome = btrim(n.cliente) where user_id = uid;
    nm := btrim(n.cliente);
  end if;
  insert into public.anotacoes (bloqueio_id, cliente_conta, cliente) values (bid, uid, nm)
    on conflict (bloqueio_id) do update set cliente_conta = uid, cliente = coalesce(nullif(btrim(anotacoes.cliente), ''), nm);
  if n.grupo is not null then
    select min(a.bloqueio_id), count(*) into princ, nl from public.anotacoes a where a.grupo = n.grupo;
  end if;
  if not exists (select 1 from public.pedidos where bloqueio_id = bid) then
    -- (Rodrigo 2026-12-11) cliente ligado a um vendedor/parceiro: a venda lançada à mão também é dele. O valor da agenda é o que o
    -- cliente paga; a comissão é a da venda do vendedor (vendas_manuais) ou a do vínculo, nunca entrando no líquido do dono.
    vcod := null; vtab := null;
    -- venda de vendedor já paga por fora (vendas_manuais.paga): fica como antes, para não pagar a comissão duas vezes
    if pb is null and n.origem = 'buzios' and n.valor > 0 and not public.e_equipe(uid)
       and not exists (select 1 from public.vendas_manuais x where x.bloqueio_id = bid and x.paga is not null) then
      begin
        select vm.vendedor, vm.comissao into vu, vc from public.vendas_manuais vm
          join public.vendedores v on v.user_id = vm.vendedor and v.ativo where vm.bloqueio_id = bid;
        if vu is null then
          select cv.vendedor into vu from public.cliente_vendedor cv join public.vendedores v on v.user_id = cv.vendedor and v.ativo
           where cv.cliente = uid and cv.ate > now();
          if vu is null then vu := public._vendedor_do_tel(n.telefone); end if;
          if vu is not null and vu <> uid then
            hh := b.horario;
            if hh in ('manha', 'tarde') and n.hora_ini ~ '^\d{1,2}:\d{2}' and n.hora_fim ~ '^\d{1,2}:\d{2}' then
              hs := extract(epoch from (n.hora_fim::time - n.hora_ini::time)) / 3600;
              if hs > 0 and hs <= 3 and public.preco_tabela(b.lancha, b.data, '3h') > 0 then hh := '3h'; end if;
            end if;
            pv := public._preco_vinculo(vu, not exists (select 1 from public.pedidos p where p.cliente = uid and p.vendedor = vu
                                                          and p.status in ('pendente', 'aprovado')), b.lancha, b.data, hh);
            vc := (pv->>'comissao')::numeric;
            nt := case when b.lancha <> 'miss-bardot' then coalesce(n.neto_dono, public._neto_hora_extra(b.lancha, b.data, b.horario, n.hora_ini, n.hora_fim, n.valor), public.preco_neto_tabela(b.lancha, b.data, hh)) end;  -- 18/12: hora extra do dono não vira comissão do vendedor
            if vc > 0 and nt > 0 then vc := least(vc, greatest(n.valor - nt, 0)); end if;
            vtab := (pv->>'tabela')::numeric;  -- tabela do período usado (3h quando o passeio é curto), para o desconto do pedido
          end if;
        end if;
        if vu = uid then vu := null; end if;
        if vu is not null then
          select codigo into vcod from public.vendedores where user_id = vu;
          vc := round(least(greatest(coalesce(vc, 0), 0), n.valor - 1), 2);
          if vcod is not null then pb := n.valor - vc; end if;
        end if;
      exception when others then vcod := null; pb := null;
      end;
    end if;
    perform set_config('app.venda_vendedor', coalesce(vcod, ''), true);
    perform set_config('app.venda_tab', coalesce(vtab::text, ''), true);
    if n.origem = 'buzios' and n.valor > 0 and coalesce(n.sinal, 0) = 0 then
      -- o grupo inteiro vence junto, no prazo da reserva principal
      bc := null;
      if n.grupo is not null then select x.criado_em into bc from public.bloqueios x where x.id = princ; end if;
      ate := public._prazo_pre_fim(coalesce(bc, b.criado_em), b.data);
      sv := coalesce(nullif(n.sinal_combinado, 0), round(n.valor / 2));
      begin
        cup := public._melhor_cupom(uid, b.lancha);
      exception when others then cup := null;
      end;
      begin
        insert into public.pedidos (cliente, lancha, data, horario, pessoas, embarque, status, bloqueio_id, preco_base, preco_cliente,
                                    hora_ini, hora_fim, sinal_valor, sinal_liberado_em, pagar_ate, cupom)
          values (uid, b.lancha, b.data, b.horario, greatest(1, least(99, coalesce(n.pessoas, 1))), n.embarque, 'pendente', bid,
                  coalesce(pb, n.valor), case when pb > 0 then n.valor end, n.hora_ini, n.hora_fim, sv, now(), ate, cup)
          returning id into pid;
      exception when others then
        begin
          insert into public.pedidos (cliente, lancha, data, horario, pessoas, embarque, status, bloqueio_id, preco_base, preco_cliente,
                                      hora_ini, hora_fim, sinal_valor, sinal_liberado_em, pagar_ate)
            values (uid, b.lancha, b.data, b.horario, greatest(1, least(99, coalesce(n.pessoas, 1))), n.embarque, 'pendente', bid,
                    coalesce(pb, n.valor), case when pb > 0 then n.valor end, n.hora_ini, n.hora_fim, sv, now(), ate)
            returning id into pid;
        exception when others then pid := null;
        end;
      end;
      -- sinal com o cupom descontado (2026-11-25): o cupom sai do total e o resto divide 50/50 (sinal combinado à mão não muda)
      if pid is not null and coalesce(n.sinal_combinado, 0) = 0 then
        select coalesce(cupom_valor, 0) into tg from public.pedidos where id = pid;
        if tg > 0 and n.valor > tg then
          sv := round((n.valor - tg) / 2);
          update public.pedidos set sinal_valor = sv where id = pid;
        end if;
        tg := null;
      end if;
      -- a mensagem do chat sai uma vez só, na reserva principal, com o sinal de todas as lanchas
      if pid is not null and (n.grupo is null or bid = princ) then
        if n.grupo is not null then
          select sum(coalesce(nullif(a.sinal_combinado, 0), round((a.valor - coalesce(x.cupom_valor, 0)) / 2))) into tg
            from public.anotacoes a left join public.pedidos x on x.bloqueio_id = a.bloqueio_id
           where a.grupo = n.grupo and a.valor > 0 and coalesce(a.sinal, 0) = 0;
        end if;
        insert into conversas(tipo, cliente) values ('suporte', uid) on conflict (cliente) where tipo = 'suporte' do nothing;
        select id into cid from conversas where tipo = 'suporte' and cliente = uid;
        tx := format('Boa notícia: %s Para confirmar a sua reserva, pague o sinal de R$ %s pelo Pix (CNPJ 32.154.099/0001-72, Búzios Lanchas) e anexe o comprovante aqui no chat, no botão de anexo. A data fica guardada para você até %s; depois disso ela volta a ficar livre.',
                     case when n.grupo is not null then 'as ' || nl || ' lanchas do seu grupo estão disponíveis! O sinal abaixo vale para todas.' else 'a lancha está disponível!' end,
                     translate(to_char(coalesce(tg, sv), 'FM999,999,990.00'), ',.', '.,'), to_char(ate at time zone 'America/Sao_Paulo', 'HH24"h"MI "de" DD/MM'));
        insert into mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'sinal:' || coalesce(tg, sv)::text || ':' || (extract(epoch from ate) * 1000)::bigint, pid);
        update conversas set ultima_em = now(), ultima_msg = left(tx, 80), anexo_liberado = true, encerrada_em = null where id = cid;
      end if;
      -- com cupom: o valor do passeio na agenda passa a ser o que o cliente paga (como no confirmar_pago), para o dono
      -- cobrar no embarque o valor certo, e a parte do dono no sinal é recalculada com esse valor
      if pid is not null and cup is not null then
        begin
          select coalesce(cupom_valor, 0) into tg from public.pedidos where id = pid;
          if tg > 0 then
            perform set_config('app.auto_op', '1', true);
            update public.anotacoes set valor = valor - tg where bloqueio_id = bid and valor > tg;
            update public.pedidos set repasse_dono = null where id = pid;
            perform set_config('app.auto_op', '', true);
          end if;
        exception when others then null;
        end;
        tg := null;
      end if;
    else
      insert into public.pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, preco_base, preco_cliente)
        values (uid, b.lancha, b.data, b.horario, greatest(1, least(99, coalesce(n.pessoas, 1))), 'aprovado', bid,
                pb, case when pb > 0 and n.valor > 0 then n.valor end);
    end if;
  else
    update public.pedidos set cliente = uid where bloqueio_id = bid and (adm or cliente is null or cliente = uid);
  end if;
  perform set_config('app.venda_vendedor', '', true);
  perform set_config('app.venda_tab', '', true);
  -- as outras lanchas do grupo entram na mesma conta
  if n.grupo is not null then
    for m in select a.bloqueio_id from public.anotacoes a where a.grupo = n.grupo and a.bloqueio_id <> bid and a.cliente_conta is null and a.origem = 'buzios' and n.origem = 'buzios' order by a.bloqueio_id loop
      perform public._ligar_passeio(m.bloqueio_id, uid);
      update public.convites set resgatado_em = now() where bloqueio_id = m.bloqueio_id and resgatado_em is null;
    end loop;
  end if;
end $function$;
