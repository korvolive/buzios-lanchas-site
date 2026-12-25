-- publicar: auto
-- Jet ski por quantidade (Rodrigo 2026-12-25): o cliente não escolhe o modelo; pede 1 ou 2 jet skis,
-- com o mesmo tempo, o mesmo modo (com instrutor ou sozinho) e o mesmo horário. O banco escolhe os livres.
-- 2 jet skis só com 2 pessoas ou mais. O Joel diz quantos estão disponíveis para o site em cada dia.
-- pedidos.jetski_valor e jetski_neto passam a ser o TOTAL (quantidade x valor de um); cada uso guarda o valor de um.

alter table public.pedidos add column if not exists jetski_qtd smallint not null default 1;
alter table public.pedidos add column if not exists jetski2 uuid references public.jetskis(id);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'pedidos_jetski_qtd_ck') then
    alter table public.pedidos add constraint pedidos_jetski_qtd_ck check (jetski_qtd between 1 and 2);
  end if;
end $$;
alter table public.jetski_usos add column if not exists seq smallint; -- 1 = 1º jet ski do pedido, 2 = 2º; vazio = jet ski depois / marcação
update public.jetski_usos set seq = 1 where seq is null and pedido_id is not null and coalesce(obs, '') not ilike 'jet ski depois%';

-- outro jet ski livre no mesmo horário (prefere p_pref), diferente de p_excl
create or replace function public._jetski_outro(p_excl uuid, p_data date, p_ini time, p_fim time, p_lancha text, p_ignora bigint, p_pref uuid, p_oculto_ok boolean)
returns uuid language sql stable security definer set search_path to 'public' as $$
  select j.id from public.jetskis j
  where j.id is distinct from p_excl and j.ativo and (not j.oculto or p_oculto_ok)
    and not public.jetski_choca(j.id, p_data, p_ini, p_fim, p_lancha, p_ignora)
  order by (j.id = p_pref) desc nulls last, j.criado_em, j.id
  limit 1
$$;
revoke all on function public._jetski_outro(uuid, date, time, time, text, bigint, uuid, boolean) from public, anon, authenticated;
grant execute on function public._jetski_outro(uuid, date, time, time, text, bigint, uuid, boolean) to service_role;

create or replace function public.tg_pedido_jetski()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare j public.jetskis; w record; a int; n numeric; c int; tot int; mudou boolean; escolha boolean; uid bigint; uid2 bigint; s int; achou int; segurado boolean;
  q int; j2 uuid; ti time; tf time;
begin
  if tg_op = 'UPDATE' then
    if (new.jetski, new.jetski_min, new.jetski_ini, new.jetski_valor, new.jetski_neto, new.jetski_cortesia, new.jetski_solo, new.jetski_qtd, new.jetski2) is distinct from (old.jetski, old.jetski_min, old.jetski_ini, old.jetski_valor, old.jetski_neto, old.jetski_cortesia, old.jetski_solo, old.jetski_qtd, old.jetski2)
       and auth.uid() is not null and not public.e_admin() and coalesce(current_setting('app.jetski_troca', true), '') <> '1' then
      new.jetski := old.jetski; new.jetski_min := old.jetski_min; new.jetski_ini := old.jetski_ini; new.jetski_valor := old.jetski_valor; new.jetski_neto := old.jetski_neto; new.jetski_cortesia := old.jetski_cortesia; new.jetski_solo := old.jetski_solo;
      new.jetski_qtd := old.jetski_qtd; new.jetski2 := old.jetski2;
    end if;
    if new.jetski_repasse is distinct from old.jetski_repasse or new.jetski_repasse_em is distinct from old.jetski_repasse_em then
      if auth.uid() is not null and not public.e_admin() then new.jetski_repasse := old.jetski_repasse; new.jetski_repasse_em := old.jetski_repasse_em; end if;
    end if;
    mudou := (new.jetski, new.jetski_min, new.jetski_ini, new.jetski_cortesia, new.jetski_solo, new.jetski_qtd, new.jetski2, new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim, new.pessoas)
             is distinct from (old.jetski, old.jetski_min, old.jetski_ini, old.jetski_cortesia, old.jetski_solo, old.jetski_qtd, old.jetski2, old.lancha, old.data, old.horario, old.hora_ini, old.hora_fim, old.pessoas);
    if not mudou then return new; end if;
    escolha := (new.jetski, new.jetski_min, new.jetski_ini, new.jetski_cortesia, new.jetski_solo, new.jetski_qtd) is distinct from (old.jetski, old.jetski_min, old.jetski_ini, old.jetski_cortesia, old.jetski_solo, old.jetski_qtd);
    if not escolha and new.status not in ('pendente', 'aprovado') then return new; end if;
  else
    new.jetski_repasse := null; new.jetski_repasse_em := null;
    escolha := true;
  end if;
  if new.jetski is null then
    new.jetski_min := null; new.jetski_ini := null; new.jetski_valor := null; new.jetski_neto := null; new.jetski_cortesia := null; new.jetski_solo := false;
    new.jetski_qtd := 1; new.jetski2 := null; return new;
  end if;
  new.jetski_solo := coalesce(new.jetski_solo, false);
  q := coalesce(new.jetski_qtd, 1); new.jetski_qtd := q;
  segurado := tg_op = 'INSERT' and coalesce(current_setting('app.jetski_segurado', true), '') <> '';
  select * into j from public.jetskis where id = new.jetski;
  if j.id is null or not j.ativo or (escolha and j.oculto and not public.e_admin() and not segurado) then
    raise exception 'JETSKI_INDISPONIVEL: este jetski não está disponível.'; end if;
  if exists (select 1 from public.lanchas l where l.slug = new.lancha and l.dados->>'tipo' = 'escuna') then
    raise exception 'JETSKI_SO_LANCHA: jetski só vai junto com lancha, não com escuna. Tire o jetski do pedido antes.'; end if;
  -- a Búzios Jet Ski só atende lanchas de Búzios (Rodrigo 2026-12-25: outras cidades não podem vender o jet ski de Búzios)
  if escolha and exists (select 1 from public.lanchas l where l.slug = new.lancha and coalesce(l.dados->>'cidade', 'buzios') <> 'buzios') then
    raise exception 'JETSKI_CIDADE: o jet ski só vai em passeios de Búzios.'; end if;
  c := case when coalesce(new.jetski_cortesia,0) > 0 and public.jetski_cort(j.cortesias, new.lancha) > 0 then public.jetski_cort(j.cortesias, new.lancha) else 0 end;
  new.jetski_cortesia := nullif(c, 0);
  if q = 2 and c > 0 then raise exception 'JETSKI_QTD: 2 jet skis só com tempo pago, sem cortesia.'; end if;
  if q = 2 and escolha and coalesce(new.pessoas, 0) < 2 then raise exception 'JETSKI_QTD: 2 jet skis só para 2 pessoas ou mais.'; end if;
  if new.jetski_ini is null or (new.jetski_min is null and c = 0) then raise exception 'JETSKI_HORARIO: escolha o tempo e o horário do jetski.'; end if;
  if escolha and not segurado and auth.uid() is not null and not public.e_admin() and coalesce(current_setting('app.jetski_troca', true), '') <> '1'
     and (new.data + new.jetski_ini) < (now() at time zone 'America/Sao_Paulo') + interval '3 hours' then
    raise exception 'JETSKI_PRAZO: o jet ski precisa ser reservado com pelo menos 3 h de antecedência.'; end if;
  if new.jetski_solo and new.jetski_min is null then
    raise exception 'JETSKI_SOZINHO: pilotar sozinho só com tempo pago (escolha o tempo).'; end if;
  if new.jetski_min is null then n := null;
  else
    n := public.jetski_neto_x(j, new.jetski_min, new.data, new.jetski_solo);
    if n is null or n <= 0 then
      if not (tg_op = 'UPDATE' and not escolha and old.jetski_valor is not null) then
        if new.jetski_solo then raise exception 'JETSKI_SOZINHO: pilotar sozinho não está à venda nesse tempo.'; end if;
        raise exception 'JETSKI_TEMPO: esse tempo de jetski não está à venda nessa data.'; end if;
    end if;
  end if;
  tot := coalesce(new.jetski_min, 0) + c;
  w := public.jetski_janela(new.horario, new.hora_ini, new.hora_fim);
  if w.ini is null or w.fim is null then
    raise exception 'JETSKI_JANELA: o jetski não vai em passeio noturno nem que passa da meia-noite. Tire o jetski do pedido antes.'; end if;
  a := extract(epoch from new.jetski_ini)::int / 60;
  if tg_op = 'UPDATE' then
    select id into uid from public.jetski_usos where pedido_id = new.id and removido_em is null and seq = 1 limit 1;
    select id into uid2 from public.jetski_usos where pedido_id = new.id and removido_em is null and seq = 2 limit 1;
  end if;
  if not escolha then
    achou := null;
    for s in select x from generate_series(w.ini + 60, w.fim - 60 - tot, 30) x order by (x = a) desc, x loop
      ti := make_time(s / 60, s % 60, 0); tf := ti + make_interval(mins => tot);
      if not public.jetski_choca(new.jetski, new.data, ti, tf, new.lancha, uid)
         and (q = 1 or public._jetski_outro(new.jetski, new.data, ti, tf, new.lancha, uid2, new.jetski2, true) is not null) then
        achou := s; exit;
      end if;
    end loop;
    if achou is null then
      raise exception 'JETSKI_OCUPADO: o jetski deste pedido (%) não cabe no novo dia/horário (ocupado ou janela curta). Tire o jetski do pedido ou escolha outro horário.', public.jetski_min_txt(tot);
    end if;
    a := achou; new.jetski_ini := make_time(a / 60, a % 60, 0);
  end if;
  if a % 30 <> 0 or a < w.ini + 60 or a + tot > w.fim - 60 then
    raise exception 'JETSKI_JANELA: o jetski tem de começar 1 h depois da saída e terminar 1 h antes da volta.'; end if;
  -- 2º jet ski: o banco escolhe um livre no mesmo horário (fica o mesmo se continuar livre)
  if q = 2 then
    ti := new.jetski_ini; tf := ti + make_interval(mins => tot);
    j2 := public._jetski_outro(new.jetski, new.data, ti, tf, new.lancha, uid2, new.jetski2, segurado or public.e_admin() or not escolha);
    if j2 is null then raise exception 'JETSKI_OCUPADO: só tem 1 jet ski livre nesse horário. Escolha outro horário ou 1 jet ski.'; end if;
    new.jetski2 := j2;
  else
    new.jetski2 := null;
  end if;
  if n is null or n <= 0 then
    if new.jetski_min is not null then new.jetski_neto := old.jetski_neto; new.jetski_valor := old.jetski_valor; return new; end if;
    new.jetski_neto := null; new.jetski_valor := null;
  else
    new.jetski_neto := n * q; new.jetski_valor := public.jetski_valor(n) * q;
  end if;
  if tg_op = 'UPDATE' and (new.jetski, new.jetski_min, new.jetski_solo, new.jetski_qtd) is not distinct from (old.jetski, old.jetski_min, old.jetski_solo, old.jetski_qtd) and old.jetski_valor is not null
     and (exists (select 1 from public.pagamentos_asaas x where x.pedido = new.id and x.pago_em is not null)
          or exists (select 1 from public.pagamentos_pp x where x.pedido = new.id and x.pago_em is not null)) then
    new.jetski_neto := old.jetski_neto; new.jetski_valor := old.jetski_valor;
  end if;
  return new;
end $function$;

create or replace function public.tg_pedido_jetski_uso()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare vivo boolean := new.status = 'aprovado' or (new.status = 'pendente' and (new.prazo_vencido_em is null or new.comprovante_em is not null));
  u bigint; u2 bigint; a time; f time; tot int; tolera boolean; h bigint; q int := coalesce(new.jetski_qtd, 1);
  vu numeric := case when new.jetski_valor is null then null else round(new.jetski_valor / greatest(coalesce(new.jetski_qtd, 1), 1), 2) end;
  nu numeric := case when new.jetski_neto is null then null else round(new.jetski_neto / greatest(coalesce(new.jetski_qtd, 1), 1), 2) end;
begin
  select id into u from public.jetski_usos where pedido_id = new.id and removido_em is null and seq = 1 limit 1;
  select id into u2 from public.jetski_usos where pedido_id = new.id and removido_em is null and seq = 2 limit 1;
  if u is null and tg_op = 'INSERT' and new.jetski is not null then
    h := nullif(current_setting('app.jetski_segurado', true), '')::bigint;
    perform set_config('app.jetski_segurado', '', true);
    if h is not null then
      begin
        update public.jetski_usos set pedido_id = new.id, seq = 1, ini = new.jetski_ini,
          fim = new.jetski_ini + make_interval(mins => coalesce(new.jetski_min, 0) + coalesce(new.jetski_cortesia, 0)),
          minutos = coalesce(new.jetski_min, 0) + coalesce(new.jetski_cortesia, 0), cortesia_min = coalesce(new.jetski_cortesia, 0),
          lancha = new.lancha, valor = vu, neto = nu, solo = coalesce(new.jetski_solo, false)
        where id = h and bloqueio_id = new.bloqueio_id and pedido_id is null and removido_em is null and jetski = new.jetski
        returning id into u;
      exception when raise_exception then u := null;
      end;
      if u is not null then
        if not vivo then update public.jetski_usos set removido_em = now() where id = u; end if;
        if q = 1 then return null; end if;
      end if;
    end if;
  end if;
  if new.jetski is null or not vivo then
    update public.jetski_usos set removido_em = now() where id in (u, u2);
    return null;
  end if;
  tot := coalesce(new.jetski_min, 0) + coalesce(new.jetski_cortesia, 0);
  a := new.jetski_ini; f := new.jetski_ini + make_interval(mins => tot);
  tolera := (tg_op = 'UPDATE' and (new.status = 'aprovado' or new.prazo_vencido_em is not null)) or h is not null;
  if u is null then
    if tolera then
      begin
        insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, pedido_id, bloqueio_id, minutos, valor, neto, criado_por, solo, seq)
          values (new.jetski, new.data, a, f, 'uso', new.lancha, new.id, new.bloqueio_id, tot, vu, nu, new.cliente, coalesce(new.jetski_solo, false), 1);
      exception when raise_exception then
        raise warning 'JETSKI_CONFLITO pedido % pago mas o jetski ficou ocupado', new.id;
        perform public.jetski_avisa_conflito(new.id);
      end;
    else
      insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, pedido_id, bloqueio_id, minutos, valor, neto, criado_por, solo, seq)
        values (new.jetski, new.data, a, f, 'uso', new.lancha, new.id, new.bloqueio_id, tot, vu, nu, new.cliente, coalesce(new.jetski_solo, false), 1);
    end if;
  else
    update public.jetski_usos set jetski = new.jetski, data = new.data, ini = a, fim = f, lancha = new.lancha, bloqueio_id = new.bloqueio_id,
      minutos = tot, valor = vu, neto = nu, solo = coalesce(new.jetski_solo, false)
    where id = u and (jetski, data, ini, fim, lancha, bloqueio_id, minutos, valor, neto, solo)
      is distinct from (new.jetski, new.data, a, f, new.lancha, new.bloqueio_id, tot, vu, nu, coalesce(new.jetski_solo, false));
  end if;
  -- 2º jet ski (mesmo horário, outro jet ski)
  if q = 2 and new.jetski2 is not null then
    if u2 is null then
      if tolera then
        begin
          insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, pedido_id, bloqueio_id, minutos, valor, neto, criado_por, solo, seq)
            values (new.jetski2, new.data, a, f, 'uso', new.lancha, new.id, new.bloqueio_id, tot, vu, nu, new.cliente, coalesce(new.jetski_solo, false), 2);
        exception when raise_exception then
          raise warning 'JETSKI_CONFLITO pedido % pago mas o 2º jetski ficou ocupado', new.id;
          perform public.jetski_avisa_conflito(new.id);
        end;
      else
        insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, pedido_id, bloqueio_id, minutos, valor, neto, criado_por, solo, seq)
          values (new.jetski2, new.data, a, f, 'uso', new.lancha, new.id, new.bloqueio_id, tot, vu, nu, new.cliente, coalesce(new.jetski_solo, false), 2);
      end if;
    else
      update public.jetski_usos set jetski = new.jetski2, data = new.data, ini = a, fim = f, lancha = new.lancha, bloqueio_id = new.bloqueio_id,
        minutos = tot, valor = vu, neto = nu, solo = coalesce(new.jetski_solo, false)
      where id = u2 and (jetski, data, ini, fim, lancha, bloqueio_id, minutos, valor, neto, solo)
        is distinct from (new.jetski2, new.data, a, f, new.lancha, new.bloqueio_id, tot, vu, nu, coalesce(new.jetski_solo, false));
    end if;
  elsif u2 is not null then
    update public.jetski_usos set removido_em = now() where id = u2;
  end if;
  return null;
end $function$;

-- lista do Joel: cada jet ski com o valor dele (o pedido guarda o total)
create or replace function public.meus_jetski_alugueis()
 returns table(jetski uuid, nome text, data date, ini time without time zone, fim time without time zone, lancha text, minutos integer, cortesia_min integer, neto numeric, situacao text, cai_em timestamp without time zone, recebido_em timestamp with time zone, metade1 numeric, cai2_em timestamp without time zone, recebido2_em timestamp with time zone)
 language sql stable security definer set search_path to 'public'
as $function$
  select u.jetski, j.nome, u.data, u.ini, u.fim, u.lancha, u.minutos, u.cortesia_min,
    nullif(coalesce(u.neto, p.jetski_neto), 0),
    case when p.jetski_repasse = 'asaas:enviando' or p.jetski_repasse2 = 'asaas:enviando' then 'enviando'
         when p.jetski_repasse2 = 'buzios' then 'retido'
         when p.jetski_repasse2 is not null then 'recebido'
         when p.jetski_repasse is not null and p.jetski_metade1 is null then 'recebido'
         when p.jetski_repasse is not null then 'metade'
         when coalesce(u.neto, p.jetski_neto, 0) = 0 then 'cortesia'
         when p.status = 'aprovado' then 'garantido'
         else 'aguardando' end,
    case when p.id is not null then public.inicio_combinado(p.data, p.horario, p.hora_ini, p.bloqueio_id) end,
    p.jetski_repasse_em,
    p.jetski_metade1,
    case when p.jetski_metade1 is not null and p.jetski_ini is not null then p.data + p.jetski_ini + make_interval(mins => coalesce(p.jetski_min, 0) + coalesce(p.jetski_cortesia, 0)) end,
    p.jetski_repasse2_em
  from public.jetski_usos u
  join public.jetskis j on j.id = u.jetski
  left join public.pedidos p on p.id = u.pedido_id
  where u.removido_em is null and u.tipo = 'uso'
    and u.data >= (now() at time zone 'America/Sao_Paulo')::date - 30
    and (j.dono = auth.uid() or public.e_admin())
  order by u.data, u.ini
$function$;

-- disponíveis para o site por dia (Rodrigo 2026-12-25): o Joel diz quantos jet skis o site pode vender no dia.
-- Por dentro, bloqueia o dia inteiro nos jet skis que sobram (os sem venda no dia). Não baixa abaixo do que já foi vendido.
create or replace function public.jetski_disponiveis_dia(p_data date)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  with js as (select j.id from public.jetskis j where j.ativo and not j.oculto and not public.jetski_em_manutencao(j.id, p_data)
                and (j.dono = auth.uid() or public.e_admin())),
       us as (select u.jetski, u.tipo, u.obs, u.ini, u.fim from public.jetski_usos u where u.data = p_data and u.removido_em is null and u.jetski in (select id from js))
  select jsonb_build_object(
    'data', p_data,
    'total', (select count(*) from js),
    'bloqueados', (select count(distinct jetski) from us where tipo = 'bloqueio' and ini = time '00:00' and fim >= time '23:59'),
    'vendidos', (select count(distinct jetski) from us where tipo = 'uso'),
    'disponiveis', (select count(*) from js) - (select count(distinct jetski) from us where tipo = 'bloqueio' and ini = time '00:00' and fim >= time '23:59'))
$$;

create or replace function public.jetski_definir_disponiveis(p_data date, p_n int)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare tot int; bl int; alvo int; x record; livres int; vend int;
begin
  if auth.uid() is null or not (public.e_admin() or exists (select 1 from public.jetski_empresa e where e.dono = auth.uid())) then raise exception 'SEM_PERMISSAO'; end if;
  if p_data < (now() at time zone 'America/Sao_Paulo')::date or p_data > (now() at time zone 'America/Sao_Paulo')::date + 730 then raise exception 'DATA'; end if;
  select count(*) into tot from public.jetskis j where j.ativo and not j.oculto and not public.jetski_em_manutencao(j.id, p_data) and (j.dono = auth.uid() or public.e_admin());
  if p_n is null or p_n < 0 or p_n > tot then raise exception 'QTD: escolha de 0 a %', tot; end if;
  alvo := tot - p_n; -- quantos jet skis ficam bloqueados o dia todo
  select count(distinct u.jetski) into bl from public.jetski_usos u join public.jetskis j on j.id = u.jetski
    where u.data = p_data and u.removido_em is null and u.tipo = 'bloqueio' and u.ini = time '00:00' and u.fim >= time '23:59'
      and j.ativo and not j.oculto and (j.dono = auth.uid() or public.e_admin());
  if bl > alvo then -- liberar: tira o bloqueio do dia de (bl - alvo) jet skis
    for x in select u.id from public.jetski_usos u join public.jetskis j on j.id = u.jetski
      where u.data = p_data and u.removido_em is null and u.tipo = 'bloqueio' and u.ini = time '00:00' and u.fim >= time '23:59'
        and j.ativo and not j.oculto and (j.dono = auth.uid() or public.e_admin())
      order by j.criado_em desc limit bl - alvo loop
      update public.jetski_usos set removido_em = now() where id = x.id;
    end loop;
  elsif bl < alvo then -- bloquear mais: só jet skis sem nada marcado no dia (os últimos da lista primeiro)
    select count(*) into livres from public.jetskis j where j.ativo and not j.oculto and not public.jetski_em_manutencao(j.id, p_data) and (j.dono = auth.uid() or public.e_admin())
      and not exists (select 1 from public.jetski_usos u where u.jetski = j.id and u.data = p_data and u.removido_em is null);
    if livres < alvo - bl then
      select count(distinct u.jetski) into vend from public.jetski_usos u join public.jetskis j on j.id = u.jetski
        where u.data = p_data and u.removido_em is null and u.tipo = 'uso' and (j.dono = auth.uid() or public.e_admin());
      raise exception 'JA_VENDIDOS: já tem % jet ski(s) vendido(s) nesse dia. Não dá para deixar menos que isso.', vend;
    end if;
    for x in select j.id from public.jetskis j where j.ativo and not j.oculto and not public.jetski_em_manutencao(j.id, p_data) and (j.dono = auth.uid() or public.e_admin())
      and not exists (select 1 from public.jetski_usos u where u.jetski = j.id and u.data = p_data and u.removido_em is null)
      order by j.criado_em desc limit alvo - bl loop
      insert into public.jetski_usos (jetski, data, ini, fim, tipo, obs, minutos, criado_por)
        values (x.id, p_data, time '00:00', time '23:59', 'bloqueio', 'fora do site (disponíveis no dia)', 1439, auth.uid());
    end loop;
  end if;
  return public.jetski_disponiveis_dia(p_data);
end $$;
revoke all on function public.jetski_definir_disponiveis(date, int) from public, anon;
grant execute on function public.jetski_definir_disponiveis(date, int) to authenticated, service_role;
revoke all on function public.jetski_disponiveis_dia(date) from public, anon;
grant execute on function public.jetski_disponiveis_dia(date) to authenticated, service_role;
