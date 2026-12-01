-- publicar: auto
-- 01/12/2026 (Rodrigo, caso JC Pescador 29/12: dono aprovou 08:58, prazo até 20:58): "o dono é informado quando ele aprova,
-- dizendo quanto tempo o cliente tem para pagar... e que se ele não pagar nesse tempo, a lancha voltará a ficar disponível
-- automaticamente. Só para os caras não ficarem me perguntando isso." Só na própria tela de aprovação, sem WhatsApp.
--
-- dono_aprovacao_ver passa a dizer o prazo REAL depois da aprovação (antes só mostrava uma estimativa antes de aprovar):
--  * consulta aprovada: pago_ate = _prazo_pre_fim(bloqueio.criado_em, data) da pré-reserva viva. Acompanha prazo estendido,
--    relançado ou encurtado (todos mexem em bloqueios.criado_em), igual a quem apaga a pré-reserva (_pre_prazo_segura).
--    pago = true quando o sinal já entrou (anotação com sinal ou comprovante).
--  * consulta aprovada cuja pré-reserva já não existe (prazo acabou, cliente desistiu): liberada = true (a lancha voltou a ficar livre).
--  * pedido feito no site: não existe pré-reserva segurando a data (só o pagamento segura). sem_prazo = true e nada de segura_ate,
--    para a tela não prometer ao dono um prazo que não existe.
-- O resto da função é a versão em produção (com o cupom de 25/11), sem mudança.

create or replace function public.dono_aprovacao_ver(tok uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare a public.aprovacoes_dono%rowtype; c public.consultas%rowtype; p public.pedidos%rowtype; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        est text; nm text; neto numeric; tot numeric; sin numeric; emb numeric; ant numeric; cli text;
        bq record; extra jsonb := '{}'::jsonb;
begin
  select * into a from public.aprovacoes_dono where token = tok;
  if a.id is null then return jsonb_build_object('estado', 'invalido'); end if;
  select nome into nm from public.lanchas where slug = a.lancha;
  -- pedido feito pelo cliente no site (sem consulta)
  if a.consulta_id is null and a.pedido_id is not null then
    select * into p from public.pedidos where id = a.pedido_id;
    if p.id is null then est := 'resolvida';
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
      extra := jsonb_build_object('sem_prazo', true,
        'pago', p.status = 'aprovado' or p.comprovante_em is not null
                or exists (select 1 from public.anotacoes n where n.bloqueio_id = p.bloqueio_id and (coalesce(n.sinal, 0) > 0 or n.comprovante_em is not null)));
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

revoke all on function public.dono_aprovacao_ver(uuid) from public, anon, authenticated;
grant execute on function public.dono_aprovacao_ver(uuid) to service_role;
