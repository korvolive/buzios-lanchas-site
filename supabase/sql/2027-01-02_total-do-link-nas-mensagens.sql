-- publicar: auto
-- Mensagens automáticas mostram o TOTAL que o link cobra (Rodrigo: nunca assustar o cliente; mensagem igual à página). 02/01/2027.
-- Idempotente, sem dado de cliente.
-- Antes: o convite da pré-reserva (VPS) e a mensagem do chat do site (_ligar_passeio) diziam só o sinal da lancha, mas o link
-- cobra sinal + jet ski + kits de pesca (+ fotógrafo, barman, bebidas): valor_online(pedido).
-- 1) total_link_bloqueio(bid): o valor que o link daquela pré-reserva vai cobrar, para a VPS montar o texto.
--    Pedido já existe: valor_online(pedido) e as partes dele. Ainda sem pedido (convite não aberto): o mesmo sinal do _ligar_passeio
--    + jet ski segurado (jetski_usos) + kits de pesca da anotação (pesca_cfg), como o pedido vai nascer.
-- 2) _ligar_passeio: a mensagem "pague o sinal de R$ X" do chat usa o total do pedido (lancha sozinha; grupo continua como era).

create or replace function public.total_link_bloqueio(p_bid bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare n public.anotacoes; b public.bloqueios; p public.pedidos; sv numeric; j numeric; k int; c record; pe numeric;
begin
  if auth.uid() is not null and not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  select * into b from public.bloqueios where id = p_bid;
  if b.id is null then return null; end if;
  select * into p from public.pedidos where bloqueio_id = p_bid order by id desc limit 1;
  if p.id is not null then
    return jsonb_build_object('pedido', p.id, 'sinal', p.sinal_valor, 'jetski', coalesce(p.jetski_valor, 0), 'pesca', coalesce(p.pesca_valor, 0),
      'pesca_kits', coalesce(p.pesca_kits, 0), 'fotografo', coalesce(p.fotografo_valor, 0), 'barman', coalesce(p.barman_valor, 0),
      'mercado', coalesce(p.mercado_valor, 0), 'total', public.valor_online(p),
      'composicao', public._sinal_com(p.jetski_valor, p.fotografo_valor, p.barman_valor, p.mercado_valor, p.pesca_valor));
  end if;
  select * into n from public.anotacoes where bloqueio_id = p_bid;
  if n.bloqueio_id is null or n.origem is distinct from 'buzios' or not (n.valor > 0) or coalesce(n.sinal, 0) > 0 then return null; end if;
  sv := coalesce(nullif(n.sinal_combinado, 0), round(n.valor / 2));
  select coalesce(sum(u.valor), 0) into j from public.jetski_usos u
   where u.bloqueio_id = p_bid and u.removido_em is null and u.tipo = 'uso' and u.pedido_id is null;
  pe := 0; k := 0;
  if n.pesca_kits > 0 then
    c := public.pesca_cfg(b.lancha);
    if c.kits is not null then
      k := least(n.pesca_kits, c.kits, coalesce(n.pessoas, n.pesca_kits));
      pe := k * c.valor;
    end if;
  end if;
  return jsonb_build_object('pedido', null, 'sinal', sv, 'jetski', j, 'pesca', pe, 'pesca_kits', k, 'fotografo', 0, 'barman', 0, 'mercado', 0,
    'total', sv + j + pe, 'composicao', public._sinal_com(j, 0, 0, 0, pe));
end $$;
revoke all on function public.total_link_bloqueio(bigint) from public, anon;
grant execute on function public.total_link_bloqueio(bigint) to authenticated, service_role;

do $$
declare s text; n text;
begin
  s := pg_get_functiondef('public._ligar_passeio(bigint, uuid)'::regprocedure);
  if position('-- 02/01/2027: total do link' in s) = 0 then
    n := s;
    n := replace(n, 'princ bigint; nl int; m record; bc timestamptz; cup bigint;', 'princ bigint; nl int; m record; bc timestamptz; cup bigint; xc text;');
    n := replace(n,
'      if pid is not null and (n.grupo is null or bid = princ) then
',
'      if pid is not null and (n.grupo is null or bid = princ) then
        -- 02/01/2027: total do link (sinal + jet ski + kits de pesca...), o mesmo valor que a página cobra
        if n.grupo is null then
          select public.valor_online(x), public._sinal_com(x.jetski_valor, x.fotografo_valor, x.barman_valor, x.mercado_valor, x.pesca_valor)
            into tg, xc from public.pedidos x where x.id = pid;
          if not (tg > sv) then tg := null; xc := null; end if;
        end if;
');
    n := replace(n, 'Para confirmar a sua reserva, pague o sinal de R$ %s pelo Pix', 'Para confirmar a sua reserva, pague %s de R$ %s pelo Pix');
    n := replace(n,
'''a lancha está disponível!'' end,
                     translate(to_char(coalesce(tg, sv)',
'''a lancha está disponível!'' end,
                     coalesce(xc, ''o sinal''), translate(to_char(coalesce(tg, sv)');
    if position('-- 02/01/2027: total do link' in n) = 0 or position('pague %s de R$ %s pelo Pix' in n) = 0
       or position('coalesce(xc, ''o sinal''), translate(' in n) = 0 or position('cup bigint; xc text;' in n) = 0 then
      raise exception '_ligar_passeio: trecho esperado não encontrado, nada foi alterado';
    end if;
    execute n;
  end if;
end $$;
revoke all on function public._ligar_passeio(bigint, uuid) from public, anon, authenticated;
grant execute on function public._ligar_passeio(bigint, uuid) to service_role;
