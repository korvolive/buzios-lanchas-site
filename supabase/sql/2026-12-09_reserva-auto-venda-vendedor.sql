-- publicar: auto
-- Rodrigo 09/12/2026: lancha com aprovação automática (hoje a Miss Bardot) libera o link sozinha também quando a venda é de
-- vendedor (cliente do link/QR do vendedor, link "Fazer uma venda" com valor combinado, parceiro com desconto do 1º passeio).
-- Antes o pedido com vendedor, oferta ou desconto de parceiro ficava esperando o "Liberar pagamento" no painel.
-- Segurança: o preço do pedido de vendedor vem em parte do site. Só libera sozinho se a base do pedido bater (até R$ 1) com o
-- que o servidor calcula: valor da oferta (tabela ofertas, criada pelo servidor) ou tabela do dia, menos a redução da comissão
-- da Búzios do vendedor (bz_pct); o desconto do parceiro volta na conta. O total é o preço do cliente (já com a comissão do
-- vendedor, que o gatilho pedido_vendedor limita no servidor), menos o cupom; o sinal é a metade, igual ao "Liberar" do painel.
-- Cliente ligado ao vendedor que volta pelo site sem o link (o servidor zera o preço do site): vale a tabela.
-- Se não bater, fica como antes (Liberar manual). Pedido ligado a pré-reserva (bloqueio) com vendedor segue como antes.
-- Idempotente (create or replace).
create or replace function public.mb_libera_sinal_sozinho()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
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
  vt := v + coalesce(new.jetski_valor, 0) + coalesce(new.fotografo_valor, 0);
  update public.pedidos set sinal_valor = v, sinal_liberado_em = now(), atualizado_em = now() where id = new.id;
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
