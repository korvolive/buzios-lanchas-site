-- publicar: auto
-- Revisão geral com o Fable (25/12/2026), lote 1: dinheiro e jet ski. Tudo idempotente.

-- 1. "Jet ski depois" pago: o horário segurado vira o uso nº 1 do pedido.
--    Desde a migração de quantidade (25/12) o gatilho do pedido procura o uso com seq = 1; sem isto ele não achava o horário
--    segurado, tentava criar outro no mesmo jet ski e horário, o banco recusava e o cliente recebia "o horário do jet ski foi
--    reservado por outro cliente" logo depois de pagar. O horário ainda ficava preso para sempre ao cancelar.
do $$
declare d text := pg_get_functiondef('public.jetski_extra_pago(bigint)'::regprocedure);
  a text := 'update public.jetski_usos set pedido_id = u.pedido, obs = ''jet ski depois #'' || u.id where id = u.hold_id;';
  b text := 'update public.jetski_usos set pedido_id = u.pedido, seq = 1, obs = ''jet ski depois #'' || u.id where id = u.hold_id;';
begin
  if position(b in d) > 0 then return; end if;
  if position(a in d) = 0 then raise exception 'jetski_extra_pago: trecho não encontrado'; end if;
  execute replace(d, a, b);
end $$;
-- usos de "jet ski depois" já ligados a um pedido (nenhum hoje) passam a ser o nº 1
update public.jetski_usos u set seq = 1
 where u.seq is null and u.pedido_id is not null and u.removido_em is null and u.obs ilike 'jet ski depois%'
   and not exists (select 1 from public.jetski_usos x where x.pedido_id = u.pedido_id and x.removido_em is null and x.seq = 1);

-- 2. Dois pedidos gravados no mesmo instante não se enxergavam e podiam pegar o mesmo jet ski no mesmo horário
--    (agora todos os clientes disputam os mesmos jet skis: o site manda sempre o primeiro livre). Trava por dia.
create or replace function public.tg_jetski_uso_confere()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  if new.tipo = 'bloqueio' then new.lancha := null; end if;
  if new.removido_em is null then
    perform pg_advisory_xact_lock(hashtext('jetski-dia:' || new.data::text));
    if public.jetski_choca(new.jetski, new.data, new.ini, new.fim, new.lancha, new.id) then
      raise exception 'JETSKI_OCUPADO: o jetski já está ocupado nesse horário (entre lanchas diferentes ficam 15 min livres antes e depois).';
    end if;
  end if;
  return new;
end $function$;

-- 3. Parte do dono recalculada pelo banco quando o administrador muda ou libera o sinal.
--    Antes a tela gravava a conta dela (só o líquido da tabela), por cima do líquido combinado, da hora extra e dos kits de pesca:
--    o dono recebia a mais (líquido combinado menor que a tabela) ou a menos (hora extra, pesca).
--    Devolve o valor novo; se o banco não souber calcular, deixa como estava e devolve nulo (a tela usa a conta antiga).
create or replace function public.recalcular_repasse(pid bigint)
 returns numeric language plpgsql security definer set search_path to 'public'
as $function$
declare antes numeric; r numeric;
begin
  if not public.e_admin() then raise exception 'Sem acesso'; end if;
  select repasse_dono into antes from public.pedidos where id = pid for update;
  if not found then return null; end if;
  update public.pedidos set repasse_dono = null where id = pid returning repasse_dono into r; -- o gatilho zz_repasse_auto preenche
  if r is null and antes is not null then update public.pedidos set repasse_dono = antes where id = pid; end if;
  return r;
end $function$;
revoke all on function public.recalcular_repasse(bigint) from public, anon;
grant execute on function public.recalcular_repasse(bigint) to authenticated, service_role;

-- 4. Tirar o jet ski de um pedido com outros adicionais: o valor da central de pagamento esquecia fotógrafo, barman,
--    bebidas e kits de pesca (em reais mostrava só o sinal; em moeda estrangeira cobrava os adicionais a menos).
do $$
declare d text := pg_get_functiondef('public.tirar_jetski(bigint)'::regprocedure);
  a text := 'case when g.moeda = ''BRL'' then p.sinal_valor';
  b text := 'case when g.moeda = ''BRL'' then p.sinal_valor + (coalesce(p.fotografo_valor,0) + coalesce(p.pesca_valor,0) + coalesce(p.barman_valor,0) + coalesce(p.mercado_valor,0))';
  a2 text := 'else ceil(g.valor * p.sinal_valor / (p.sinal_valor + p.jetski_valor)) end';
  b2 text := 'else ceil(g.valor * (p.sinal_valor + (coalesce(p.fotografo_valor,0) + coalesce(p.pesca_valor,0) + coalesce(p.barman_valor,0) + coalesce(p.mercado_valor,0))) / (p.sinal_valor + p.jetski_valor + (coalesce(p.fotografo_valor,0) + coalesce(p.pesca_valor,0) + coalesce(p.barman_valor,0) + coalesce(p.mercado_valor,0)))) end';
begin
  if position(b2 in d) > 0 then return; end if;
  if position(a in d) = 0 or position(a2 in d) = 0 then raise exception 'tirar_jetski: trecho não encontrado'; end if;
  execute replace(replace(d, a2, b2), a, b);
end $$;
