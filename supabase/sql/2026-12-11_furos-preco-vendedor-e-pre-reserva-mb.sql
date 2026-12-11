-- publicar: auto
-- Revisão de segurança 2026-12-11 (dois furos na reserva pelo site). Idempotente.
--
-- 1) (média) Pedido de vendedor/link/oferta feito direto pelo site aceitava o preco_base que vinha da tela: um cliente logado com
--    código público de vendedor podia inserir um pedido com base baixa e o sinal saía menor (dono aprovando lancha parceira).
--    Agora o servidor manda: em pedido do site (cliente logado, não admin) com vendedor ou oferta, preco_base nasce da TABELA
--    (preco_tabela). Depois os gatilhos de sempre aplicam as regras que estão no ar: pedido_oferta troca pelo valor da oferta,
--    pedido_vendedor aplica bz_pct (base reduzida) ou o 1º passeio do parceiro (_parc_bz_total, PR 1522: tabela - desconto,
--    comissão saindo da parte da Búzios). preco_cliente continua limitado pelo pedido_vendedor (entre a base e o teto do vendedor).
--    Pedido sem vendedor e sem oferta: igual a antes (preço zerado, vale a tabela).
--
-- 2) (baixa) Pedido do site na Miss Bardot virava pré-reserva sozinho (zz_mb_libera_sinal -> _pre_reserva_do_pedido, que pula a
--    trava de "1 pré-reserva sem sinal por cliente"), então uma conta segurava até 5 horários sem pagar. Agora o banco só cria a
--    pré-reserva automática se o cliente (conta ou WhatsApp) não tiver outra pré-reserva sem sinal em aberto. Se tiver, o pedido
--    segue como era antes de 11/12: sinal liberado, sem segurar o horário. Trava por cliente contra dois pedidos ao mesmo tempo.
--    Aprovação do dono/admin (dono_aprovar, liberar_sinal) não muda.

-- 1) preço do site conferido no servidor -------------------------------------------------------------------------------------------
create or replace function public._preco_base_servidor()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  if current_user not in ('authenticated', 'anon') or public.e_admin() then return new; end if;
  if new.oferta is null and nullif(btrim(coalesce(new.vendedor_cod, '')), '') is null then
    new.preco_base := null;
    new.preco_cliente := null;
    return new;
  end if;
  -- (segurança 2026-12-11) vendedor/oferta: a base nunca vem da tela; nasce da tabela e os gatilhos seguintes aplicam
  -- oferta (pedido_oferta), bz_pct e 1º passeio do parceiro (pedido_vendedor)
  new.preco_base := nullif(public.preco_tabela(new.lancha, new.data, new.horario), 0);
  if new.preco_base is null then new.preco_cliente := null; end if;
  return new;
end $function$;

-- 2) uma pré-reserva sem sinal por cliente também no pedido automático da Miss Bardot -------------------------------------------
create or replace function public._cliente_tem_pre_aberta(p_uid uuid, p_ignorar bigint default null)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with c as (select public._tel_chave(cl.whatsapp) k from public.clientes cl where cl.user_id = p_uid)
  select exists (
    select 1
      from public.bloqueios xb join public.anotacoes xa on xa.bloqueio_id = xb.id
     where xb.id is distinct from p_ignorar
       and xb.data >= (now() at time zone 'America/Sao_Paulo')::date
       and xa.origem = 'buzios' and coalesce(xa.valor, 0) > 0
       and coalesce(xa.sinal, 0) = 0 and xa.comprovante is null
       and (xa.cliente_conta = p_uid
            or exists (select 1 from c where length(c.k) >= 8 and public._tel_chave(xa.telefone) = c.k))
       and not exists (select 1 from public.pedidos p where p.bloqueio_id = xb.id
                        and (p.status = 'aprovado' or p.comprovante_em is not null
                             or exists (select 1 from public.pagamentos_asaas g where g.pedido = p.id and g.pago_em is not null)
                             or exists (select 1 from public.pagamentos_pp g where g.pedido = p.id and (g.pago_em is not null or g.captura is not null)))))
$function$;
revoke all on function public._cliente_tem_pre_aberta(uuid, bigint) from public, anon, authenticated;
grant execute on function public._cliente_tem_pre_aberta(uuid, bigint) to service_role;

create or replace function public.mb_libera_sinal_sozinho()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v numeric; vt numeric; cid bigint; tx text; ocupado boolean; tab numeric; esp numeric; tot numeric; ov numeric;
begin
  if not public.lancha_auto(new.lancha) or new.status <> 'pendente' or new.sinal_liberado_em is not null
     or new.horario not in ('manha','tarde','dia') or new.data < current_date then
    return new;
  end if;
  -- venda de vendedor/link/parceiro ligada a pré-reserva: segue o caminho dela (como antes de 09/12)
  if (new.vendedor is not null or new.oferta is not null or new.desc_parceiro is not null) and new.bloqueio_id is not null then
    return new;
  end if;
  if public._epoca(new.data) = 'reveillon' or public._feriadao(new.data, (select sem_feriados from public.precos where lancha = new.lancha)) is not null then
    return new;
  end if;
  select exists(select 1 from public.bloqueios b where b.lancha = new.lancha and b.data = new.data
                  and b.revenda is null and (b.horario = new.horario or b.horario = 'dia' or new.horario = 'dia')) into ocupado;
  ocupado := ocupado or public._choca_janela(new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim, null);
  if ocupado then return new; end if;
  if exists(select 1 from public.pedidos x where x.id <> new.id and x.lancha = new.lancha and x.data = new.data and x.status = 'pendente'
              and x.sinal_liberado_em is not null and (x.horario = new.horario or x.horario = 'dia' or new.horario = 'dia')) then return new; end if;
  if exists(select 1 from public.manutencoes m where to_jsonb(m)->>'lancha' = new.lancha
              and new.data between (to_jsonb(m)->>'de')::date and (to_jsonb(m)->>'ate')::date) then
    return new;
  end if;
  tab := public._valor_na_data(new.lancha, new.data, new.horario, false);
  if not (tab > 0) then return new; end if;
  if new.vendedor is null and new.oferta is null and new.desc_parceiro is null then
    tot := tab;
  elsif new.preco_base is null and new.preco_cliente is null and new.oferta is null and new.desc_parceiro is null then
    tot := tab; -- cliente ligado ao vendedor que voltou pelo site sem o link: o servidor zerou o preço do site, vale a tabela (igual ao painel)
  else
    -- venda de vendedor (Rodrigo 2026-12-09): confere a base no servidor antes de liberar
    if new.oferta is not null then select o.valor into ov from public.ofertas o where o.id = new.oferta; end if;
    esp := case when ov > 0 then ov else tab end;
    if new.bz_pct is not null then esp := tab - public._bz_reducao(new.lancha, new.data, new.horario, new.bz_pct); end if;
    if not (new.preco_base > 0) or abs(new.preco_base + coalesce(new.desc_parceiro, 0) - esp) > 1 then return new; end if;
    tot := coalesce(new.preco_cliente, new.preco_base);
    if not (tot >= new.preco_base) then return new; end if;
  end if;
  v := round(greatest(tot - coalesce(new.cupom_valor, 0), 0) / 2, 2); -- cupom sai do total (2026-11-25)
  if not (v > 0) then return new; end if;
  vt := v + coalesce(new.jetski_valor, 0) + coalesce(new.fotografo_valor, 0) + coalesce(new.pesca_valor, 0);
  update public.pedidos set sinal_valor = v, sinal_liberado_em = now(), atualizado_em = now() where id = new.id;
  -- pré-reserva igual à do Lucas (Rodrigo 2026-12-11): guarda o horário até o prazo padrão; falhou = segue sem ela, como antes
  -- (segurança 2026-12-11) só 1 pré-reserva sem sinal por cliente: se já tem outra em aberto, este pedido não segura o horário
  begin
    perform pg_advisory_xact_lock(hashtext('pre-cliente:' || new.cliente::text));
    if not public._cliente_tem_pre_aberta(new.cliente, null) then
      perform public._pre_reserva_do_pedido(new.id);
    end if;
  exception when others then
    raise warning 'pré-reserva do pedido % não nasceu: %', new.id, sqlerrm;
  end;
  insert into public.conversas(tipo, cliente) values ('suporte', new.cliente) on conflict (cliente) where tipo = 'suporte' do nothing;
  select id into cid from public.conversas where tipo = 'suporte' and cliente = new.cliente;
  tx := format('Boa notícia: a lancha está disponível! Para confirmar a sua reserva, pague %s de R$ %s no botão "Pagar o sinal" (Pix ou cartão). Assim que o pagamento cair, a reserva se confirma automaticamente.',
               case when coalesce(new.jetski_valor, 0) > 0 and coalesce(new.fotografo_valor, 0) > 0 then 'o sinal da lancha com o jetski e o fotógrafo' when coalesce(new.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' when coalesce(new.fotografo_valor, 0) > 0 then 'o sinal da lancha com o fotógrafo' else 'o sinal' end,
               translate(to_char(vt, 'FM999,999,990.00'), ',.', '.,'));
  insert into public.mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'sinal:' || vt::text, new.id);
  update public.mensagens set texto = split_part(texto, ' Agora vamos conferir', 1) where pedido = new.id and sistema like 'pedido:%';
  update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), anexo_liberado = true, encerrada_em = null where id = cid;
  return new;
end $function$;
