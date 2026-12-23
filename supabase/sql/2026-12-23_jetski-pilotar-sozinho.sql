-- publicar: auto
-- Jet ski: dois jeitos de andar (Rodrigo 2026-12-23)
--   * com instrutor (padrão, o preço da tabela de cada jet ski): sem habilitação, vai junto com o instrutor e não pilota;
--   * pilotar sozinho: só quem tem habilitação de motonauta E paga o valor de "sozinho". Sem pagar, vai com o instrutor.
-- O valor de "sozinho" é da empresa (o mesmo para todos os jet skis, o ano inteiro): jetski_empresa.solo = {"30": neto, "60": neto, ...}
-- É o neto TOTAL do Joel para pilotar sozinho (no lugar do preço com instrutor); a Búzios põe a comissão por cima (jetski_valor).
-- Rodrigo 23/12: o cliente escolhe só 4 opções: 30 min e 1 h, com instrutor (Joel 400 / 750) ou sozinho (Joel 650 / 1100).
-- Por isso os tempos de 1h30 a 3h saem da tabela dos 5 jet skis.
-- Idempotente.

alter table public.jetski_empresa add column if not exists solo jsonb not null default '{}'::jsonb;
alter table public.pedidos add column if not exists jetski_solo boolean not null default false;
alter table public.consultas add column if not exists jetski_solo boolean not null default false;
alter table public.jetski_usos add column if not exists solo boolean not null default false;
alter table public.jetski_extras add column if not exists solo boolean not null default false;

update public.jetski_empresa
   set solo = '{"30":650,"60":1100}'::jsonb, atualizado_em = now()
 where coalesce(solo, '{}'::jsonb) = '{}'::jsonb;
-- só 30 min e 1 h (só mexe em quem ainda tem a tabela de 23/12 com 1h30 a 3h)
update public.jetskis set precos = '{"baixa:30":400,"baixa:60":750}'::jsonb, atualizado_em = now()
 where precos = '{"baixa:30":400,"baixa:60":750,"baixa:90":1125,"baixa:120":1500,"baixa:150":1875,"baixa:180":2250}'::jsonb;

-- neto (Joel) de pilotar sozinho por tempo; null = não vende sozinho nesse tempo
create or replace function public._jetski_solo_neto(m int)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select case when m between 30 and 180 and m % 30 = 0 then
    (select case when nullif(e.solo->>(m::text), '')::numeric > 0 then nullif(e.solo->>(m::text), '')::numeric end
       from public.jetski_empresa e order by e.id limit 1) end
$$;
revoke all on function public._jetski_solo_neto(int) from public, anon, authenticated;
grant execute on function public._jetski_solo_neto(int) to service_role;

-- neto do aluguel: com instrutor = tabela do jet ski; sozinho = tabela da empresa, só nos tempos que o jet ski vende
create or replace function public.jetski_neto_x(j public.jetskis, m int, d date, solo boolean)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select case when coalesce(public.jetski_neto(j, m, d), 0) <= 0 then null
              when coalesce(solo, false) then public._jetski_solo_neto(m)
              else public.jetski_neto(j, m, d) end
$$;
revoke all on function public.jetski_neto_x(public.jetskis, int, date, boolean) from public, anon, authenticated;
grant execute on function public.jetski_neto_x(public.jetskis, int, date, boolean) to service_role;

-- tabela pública de "pilotar sozinho" (valor para o cliente, com a comissão), para o site e a página de pagamento
create or replace function public.jetski_sozinho_site()
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_object_agg(m::text, public.jetski_valor(public._jetski_solo_neto(m))), '{}'::jsonb)
    from generate_series(30, 180, 30) m where public._jetski_solo_neto(m) > 0
$$;
revoke all on function public.jetski_sozinho_site() from public;
grant execute on function public.jetski_sozinho_site() to anon, authenticated, service_role;

-- pedido: o banco põe o valor (com instrutor ou sozinho); cliente não muda depois (só admin, troca, jet ski depois, Lucas antes de pagar)
create or replace function public.tg_pedido_jetski()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare j public.jetskis; w record; a int; n numeric; c int; tot int; mudou boolean; escolha boolean; uid bigint; s int; achou int; segurado boolean;
begin
  if tg_op = 'UPDATE' then
    if (new.jetski, new.jetski_min, new.jetski_ini, new.jetski_valor, new.jetski_neto, new.jetski_cortesia, new.jetski_solo) is distinct from (old.jetski, old.jetski_min, old.jetski_ini, old.jetski_valor, old.jetski_neto, old.jetski_cortesia, old.jetski_solo)
       and auth.uid() is not null and not public.e_admin() and coalesce(current_setting('app.jetski_troca', true), '') <> '1' then
      new.jetski := old.jetski; new.jetski_min := old.jetski_min; new.jetski_ini := old.jetski_ini; new.jetski_valor := old.jetski_valor; new.jetski_neto := old.jetski_neto; new.jetski_cortesia := old.jetski_cortesia; new.jetski_solo := old.jetski_solo;
    end if;
    if new.jetski_repasse is distinct from old.jetski_repasse or new.jetski_repasse_em is distinct from old.jetski_repasse_em then
      if auth.uid() is not null and not public.e_admin() then new.jetski_repasse := old.jetski_repasse; new.jetski_repasse_em := old.jetski_repasse_em; end if;
    end if;
    mudou := (new.jetski, new.jetski_min, new.jetski_ini, new.jetski_cortesia, new.jetski_solo, new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim)
             is distinct from (old.jetski, old.jetski_min, old.jetski_ini, old.jetski_cortesia, old.jetski_solo, old.lancha, old.data, old.horario, old.hora_ini, old.hora_fim);
    if not mudou then return new; end if;
    escolha := (new.jetski, new.jetski_min, new.jetski_ini, new.jetski_cortesia, new.jetski_solo) is distinct from (old.jetski, old.jetski_min, old.jetski_ini, old.jetski_cortesia, old.jetski_solo);
    if not escolha and new.status not in ('pendente', 'aprovado') then return new; end if;
  else
    new.jetski_repasse := null; new.jetski_repasse_em := null;
    escolha := true;
  end if;
  if new.jetski is null then
    new.jetski_min := null; new.jetski_ini := null; new.jetski_valor := null; new.jetski_neto := null; new.jetski_cortesia := null; new.jetski_solo := false; return new;
  end if;
  new.jetski_solo := coalesce(new.jetski_solo, false);
  segurado := tg_op = 'INSERT' and coalesce(current_setting('app.jetski_segurado', true), '') <> '';
  select * into j from public.jetskis where id = new.jetski;
  if j.id is null or not j.ativo or (escolha and j.oculto and not public.e_admin() and not segurado) then
    raise exception 'JETSKI_INDISPONIVEL: este jetski não está disponível.'; end if;
  if exists (select 1 from public.lanchas l where l.slug = new.lancha and l.dados->>'tipo' = 'escuna') then
    raise exception 'JETSKI_SO_LANCHA: jetski só vai junto com lancha, não com escuna. Tire o jetski do pedido antes.'; end if;
  c := case when coalesce(new.jetski_cortesia,0) > 0 and public.jetski_cort(j.cortesias, new.lancha) > 0 then public.jetski_cort(j.cortesias, new.lancha) else 0 end;
  new.jetski_cortesia := nullif(c, 0);
  if new.jetski_ini is null or (new.jetski_min is null and c = 0) then raise exception 'JETSKI_HORARIO: escolha o tempo e o horário do jetski.'; end if;
  if new.jetski_solo and new.jetski_min is null then
    raise exception 'JETSKI_SOZINHO: pilotar sozinho só com tempo pago (escolha o tempo).'; end if;
  if new.jetski_min is null then n := null;
  else
    n := public.jetski_neto_x(j, new.jetski_min, new.data, new.jetski_solo);
    if n is null or n <= 0 then
      -- pedido já pago que mudou de data: o tempo combinado continua, com o valor já pago (abaixo)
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
  if not escolha then
    select id into uid from public.jetski_usos where pedido_id = new.id and removido_em is null limit 1;
    achou := null;
    for s in select x from generate_series(w.ini + 60, w.fim - 60 - tot, 30) x order by (x = a) desc, x loop
      if not public.jetski_choca(new.jetski, new.data, make_time(s / 60, s % 60, 0), make_time(s / 60, s % 60, 0) + make_interval(mins => tot), new.lancha, uid) then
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
  if n is null or n <= 0 then
    if new.jetski_min is not null then new.jetski_neto := old.jetski_neto; new.jetski_valor := old.jetski_valor; return new; end if;
    new.jetski_neto := null; new.jetski_valor := null;
  else
    new.jetski_neto := n; new.jetski_valor := public.jetski_valor(n);
  end if;
  if tg_op = 'UPDATE' and (new.jetski, new.jetski_min, new.jetski_solo) is not distinct from (old.jetski, old.jetski_min, old.jetski_solo) and old.jetski_valor is not null
     and (exists (select 1 from public.pagamentos_asaas x where x.pedido = new.id and x.pago_em is not null)
          or exists (select 1 from public.pagamentos_pp x where x.pedido = new.id and x.pago_em is not null)) then
    new.jetski_neto := old.jetski_neto; new.jetski_valor := old.jetski_valor;
  end if;
  return new;
end $function$;

-- horário segurado (pedido do Lucas aprovado): leva junto o "sozinho"
create or replace function public.tg_pedido_jetski_segurado()
 returns trigger language plpgsql set search_path to 'public'
as $function$
declare h public.jetski_usos; j public.jetskis; w record; a int; m int;
begin
  perform set_config('app.jetski_segurado', '', true);
  if new.bloqueio_id is null or new.jetski is not null or current_user in ('authenticated', 'anon') then return new; end if;
  select * into h from public.jetski_usos u where u.bloqueio_id = new.bloqueio_id and u.pedido_id is null and u.removido_em is null and u.tipo = 'uso' order by u.id limit 1;
  if h.id is null then return new; end if;
  select * into j from public.jetskis where id = h.jetski;
  w := public.jetski_janela(new.horario, new.hora_ini, new.hora_fim);
  a := extract(epoch from h.ini)::int / 60;
  m := h.minutos - coalesce(h.cortesia_min, 0);
  if j.id is null or not j.ativo or w.ini is null or w.fim is null or a < w.ini + 60 or a + h.minutos > w.fim - 60
     or (m > 0 and public.jetski_neto_x(j, m, new.data, h.solo) is null) or (m <= 0 and coalesce(h.cortesia_min, 0) = 0)
     or (coalesce(h.cortesia_min, 0) > 0 and public.jetski_cort(j.cortesias, new.lancha) = 0)
     or exists (select 1 from public.lanchas l where l.slug = new.lancha and l.dados->>'tipo' = 'escuna') then
    update public.jetski_usos set removido_em = now(), obs = left(concat_ws(' · ', obs, 'não coube no pedido'), 200) where id = h.id;
    return new;
  end if;
  new.jetski := h.jetski; new.jetski_ini := h.ini; new.jetski_min := nullif(m, 0); new.jetski_cortesia := nullif(h.cortesia_min, 0);
  new.jetski_solo := coalesce(h.solo, false) and m > 0;
  perform set_config('app.jetski_segurado', h.id::text, true);
  return new;
end $function$;

-- agenda do Joel: o uso do jet ski mostra quem vai pilotar sozinho
create or replace function public.tg_pedido_jetski_uso()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare vivo boolean := new.status = 'aprovado' or (new.status = 'pendente' and (new.prazo_vencido_em is null or new.comprovante_em is not null));
  u bigint; a time; f time; tot int; tolera boolean; h bigint;
begin
  select id into u from public.jetski_usos where pedido_id = new.id and removido_em is null limit 1;
  if u is null and tg_op = 'INSERT' and new.jetski is not null then
    h := nullif(current_setting('app.jetski_segurado', true), '')::bigint;
    perform set_config('app.jetski_segurado', '', true);
    if h is not null then
      begin
        update public.jetski_usos set pedido_id = new.id, ini = new.jetski_ini,
          fim = new.jetski_ini + make_interval(mins => coalesce(new.jetski_min, 0) + coalesce(new.jetski_cortesia, 0)),
          minutos = coalesce(new.jetski_min, 0) + coalesce(new.jetski_cortesia, 0), cortesia_min = coalesce(new.jetski_cortesia, 0),
          lancha = new.lancha, valor = new.jetski_valor, neto = new.jetski_neto, solo = coalesce(new.jetski_solo, false)
        where id = h and bloqueio_id = new.bloqueio_id and pedido_id is null and removido_em is null and jetski = new.jetski
        returning id into u;
      exception when raise_exception then u := null;
      end;
      if u is not null then
        if not vivo then update public.jetski_usos set removido_em = now() where id = u; end if;
        return null;
      end if;
    end if;
  end if;
  if new.jetski is null or not vivo then
    if u is not null then update public.jetski_usos set removido_em = now() where id = u; end if;
    return null;
  end if;
  tot := coalesce(new.jetski_min, 0) + coalesce(new.jetski_cortesia, 0);
  a := new.jetski_ini; f := new.jetski_ini + make_interval(mins => tot);
  if u is null then
    -- veio do segurado e não deu para adotar: nunca derruba a criação do pedido (avisa o conflito)
    tolera := (tg_op = 'UPDATE' and (new.status = 'aprovado' or new.prazo_vencido_em is not null)) or h is not null;
    if tolera then
      begin
        insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, pedido_id, bloqueio_id, minutos, valor, neto, criado_por, solo)
          values (new.jetski, new.data, a, f, 'uso', new.lancha, new.id, new.bloqueio_id, tot, new.jetski_valor, new.jetski_neto, new.cliente, coalesce(new.jetski_solo, false));
      exception when raise_exception then
        raise warning 'JETSKI_CONFLITO pedido % pago mas o jetski ficou ocupado', new.id;
        perform public.jetski_avisa_conflito(new.id);
      end;
    else
      insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, pedido_id, bloqueio_id, minutos, valor, neto, criado_por, solo)
        values (new.jetski, new.data, a, f, 'uso', new.lancha, new.id, new.bloqueio_id, tot, new.jetski_valor, new.jetski_neto, new.cliente, coalesce(new.jetski_solo, false));
    end if;
  else
    update public.jetski_usos set jetski = new.jetski, data = new.data, ini = a, fim = f, lancha = new.lancha, bloqueio_id = new.bloqueio_id,
      minutos = tot, valor = new.jetski_valor, neto = new.jetski_neto, solo = coalesce(new.jetski_solo, false)
    where id = u and (jetski, data, ini, fim, lancha, bloqueio_id, minutos, valor, neto, solo)
      is distinct from (new.jetski, new.data, a, f, new.lancha, new.bloqueio_id, tot, new.jetski_valor, new.jetski_neto, coalesce(new.jetski_solo, false));
  end if;
  return null;
end $function$;

-- confere a escolha do Lucas (agora com "sozinho"); a versão antiga chama esta com sozinho = não
create or replace function public._jetski_confere(p_jetski uuid, p_lancha text, p_horario text, p_hi text, p_hf text, p_min integer, p_ini time without time zone, p_cortesia boolean, p_oculto_ok boolean, p_data date, p_solo boolean,
  OUT ini time without time zone, OUT tot integer, OUT cortesia integer, OUT valor numeric, OUT neto numeric)
 returns record language plpgsql stable security definer set search_path to 'public'
as $function$
declare j public.jetskis; w record; a int;
begin
  select * into j from public.jetskis where id = p_jetski;
  if j.id is null or not j.ativo or (j.oculto and not p_oculto_ok) then
    raise exception 'JETSKI_INDISPONIVEL: este jetski não está disponível.'; end if;
  if exists (select 1 from public.lanchas l where l.slug = p_lancha and l.dados->>'tipo' = 'escuna') then
    raise exception 'JETSKI_SO_LANCHA: jetski só vai junto com lancha, não com escuna.'; end if;
  cortesia := case when coalesce(p_cortesia, false) and public.jetski_cort(j.cortesias, p_lancha) > 0 then public.jetski_cort(j.cortesias, p_lancha) else 0 end;
  if p_ini is null or (p_min is null and cortesia = 0) then raise exception 'JETSKI_HORARIO: escolha o tempo e o horário do jetski.'; end if;
  if coalesce(p_solo, false) and p_min is null then raise exception 'JETSKI_SOZINHO: pilotar sozinho só com tempo pago (escolha o tempo).'; end if;
  if p_min is not null then
    neto := public.jetski_neto_x(j, p_min, p_data, coalesce(p_solo, false));
    if neto is null or neto <= 0 then
      if coalesce(p_solo, false) then raise exception 'JETSKI_SOZINHO: pilotar sozinho não está à venda nesse tempo (veja a tabela do jetski_cotar).'; end if;
      raise exception 'JETSKI_TEMPO: esse tempo de jetski não está à venda nessa data (veja a tabela do jetski_cotar).'; end if;
    valor := public.jetski_valor(neto);
  end if;
  tot := coalesce(p_min, 0) + cortesia;
  w := public.jetski_janela(p_horario, p_hi, p_hf);
  if w.ini is null or w.fim is null then
    raise exception 'JETSKI_JANELA: o jetski não vai em passeio noturno nem que passa da meia-noite.'; end if;
  a := extract(epoch from p_ini)::int / 60;
  if a % 30 <> 0 or a < w.ini + 60 or a + tot > w.fim - 60 then
    raise exception 'JETSKI_JANELA: o jetski tem de começar 1 h depois da saída e terminar 1 h antes da volta (início de 30 em 30 min).'; end if;
  ini := p_ini;
end $function$;
revoke all on function public._jetski_confere(uuid, text, text, text, text, integer, time, boolean, boolean, date, boolean) from public, anon, authenticated;
grant execute on function public._jetski_confere(uuid, text, text, text, text, integer, time, boolean, boolean, date, boolean) to service_role;

create or replace function public._jetski_confere(p_jetski uuid, p_lancha text, p_horario text, p_hi text, p_hf text, p_min integer, p_ini time without time zone, p_cortesia boolean, p_oculto_ok boolean, p_data date,
  OUT ini time without time zone, OUT tot integer, OUT cortesia integer, OUT valor numeric, OUT neto numeric)
 returns record language sql stable security definer set search_path to 'public'
as $function$
  select * from public._jetski_confere(p_jetski, p_lancha, p_horario, p_hi, p_hf, p_min, p_ini, p_cortesia, p_oculto_ok, p_data, false)
$function$;

create or replace function public._jetski_segura(bid bigint, c public.consultas)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare k record; s int; achou int; w record; err text;
begin
  if c.jetski is null then return null; end if;
  begin
    select * into k from public._jetski_confere(c.jetski, c.lancha, c.horario, c.hora_ini, c.hora_fim, c.jetski_min, c.jetski_ini, c.jetski_cortesia, true, c.data, coalesce(c.jetski_solo, false));
    w := public.jetski_janela(c.horario, c.hora_ini, c.hora_fim);
    achou := null;
    for s in select x from generate_series(w.ini + 60, w.fim - 60 - k.tot, 30) x
             order by (x = extract(epoch from k.ini)::int / 60) desc, abs(x - extract(epoch from k.ini)::int / 60), x loop
      if not public.jetski_choca(c.jetski, c.data, make_time(s / 60, s % 60, 0), make_time(s / 60, s % 60, 0) + make_interval(mins => k.tot), c.lancha, null) then
        achou := s; exit; end if;
    end loop;
    if achou is null then raise exception 'JETSKI_OCUPADO: o jetski não tem mais horário livre nesse passeio.'; end if;
    insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, bloqueio_id, minutos, cortesia_min, valor, neto, obs, criado_por, solo)
      values (c.jetski, c.data, make_time(achou / 60, achou % 60, 0), make_time(achou / 60, achou % 60, 0) + make_interval(mins => k.tot), 'uso', c.lancha, bid,
              k.tot, coalesce(k.cortesia, 0), k.valor, k.neto, 'Segurado na aprovação (pedido do Lucas)', auth.uid(), coalesce(c.jetski_solo, false));
    return jsonb_build_object('ok', true, 'ini', to_char(make_time(achou / 60, achou % 60, 0), 'HH24:MI'), 'minutos', k.tot,
      'cortesia', nullif(k.cortesia, 0), 'valor', k.valor, 'sozinho', coalesce(c.jetski_solo, false), 'mudou_horario', achou <> extract(epoch from k.ini)::int / 60);
  exception when others then
    err := sqlerrm;
    update public.anotacoes set obs = left(concat_ws(' · ', nullif(obs, ''), 'Jetski ficou de fora: ' || err), 300) where bloqueio_id = bid;
    return jsonb_build_object('ok', false, 'erro', err);
  end;
end $function$;

-- Lucas: lançar com p_jetski_sozinho (só quando o cliente disse que tem habilitação e quer pilotar sozinho pagando o valor de sozinho)
drop function if exists public.lancar_reserva_com_jetski(text, date, text, integer, text, text, text, text, text, numeric, numeric, text, text, text, uuid, integer, text, boolean);
create or replace function public.lancar_reserva_com_jetski(p_lancha text, p_data date, p_horario text, p_pessoas integer, p_nome text, p_tel text, p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_valor numeric DEFAULT NULL::numeric, p_sinal numeric DEFAULT NULL::numeric, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text, p_jetski uuid DEFAULT NULL::uuid, p_jetski_min integer DEFAULT NULL::integer, p_jetski_ini text DEFAULT NULL::text, p_jetski_cortesia boolean DEFAULT false, p_jetski_sozinho boolean DEFAULT false)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare nid bigint; r jsonb; k record; ji time; jr jsonb; u public.jetski_usos; so boolean := coalesce(p_jetski_sozinho, false);
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if p_jetski is not null then
    if coalesce(p_jetski_ini, '') !~ '^\d{1,2}:\d{2}$' then raise exception 'JETSKI_HORARIO: horário do jetski no formato HH:MM.'; end if;
    ji := p_jetski_ini::time;
    select * into k from public._jetski_confere(p_jetski, p_lancha, p_horario, p_hora_ini, p_hora_fim, p_jetski_min, ji, p_jetski_cortesia, public.e_admin(), p_data, so);
    if public.jetski_choca(p_jetski, p_data, k.ini, k.ini + make_interval(mins => k.tot), p_lancha, null) then
      raise exception 'JETSKI_OCUPADO: o jetski já está ocupado nesse horário. Livres para %: %', public.jetski_min_txt(k.tot),
        coalesce(nullif(array_to_string(public._jetski_livres(p_jetski, p_data, p_lancha, p_horario, p_hora_ini, p_hora_fim, k.tot), ', '), ''), 'nenhum');
    end if;
  end if;
  nid := public.lancar_pedido_operador(p_lancha, p_data, p_horario, p_pessoas, p_nome, p_tel, p_email, p_lang, p_embarque, p_valor, p_sinal, p_hora_ini, p_hora_fim, p_obs);
  if p_jetski is null then
    update public.consultas set jetski = null, jetski_min = null, jetski_ini = null, jetski_cortesia = null, jetski_solo = false where id = nid and jetski is not null;
  else
    jr := jsonb_build_object('tempo', public.jetski_min_txt(k.tot), 'ini', to_char(k.ini, 'HH24:MI'), 'cortesia', nullif(k.cortesia, 0), 'valor', k.valor, 'sozinho', so);
    update public.consultas set jetski = p_jetski, jetski_min = p_jetski_min, jetski_ini = k.ini, jetski_cortesia = k.cortesia > 0, jetski_solo = so,
           obs = left(concat_ws(' · ', nullif(obs, ''), 'Jetski ' || public.jetski_min_txt(k.tot) || ' às ' || to_char(k.ini, 'HH24:MI')
                 || case when so then ' (cliente pilota sozinho, tem habilitação)' else ' (com instrutor)' end
                 || case when k.cortesia > 0 then ' (com ' || k.cortesia || ' min de cortesia)' else '' end
                 || case when k.valor > 0 then ', R$ ' || k.valor else ', cortesia' end), 300)
     where id = nid;
  end if;
  if not public.lancha_auto(p_lancha) then return jsonb_build_object('cid', nid, 'auto', false, 'jetski', jr); end if;
  perform set_config('app.auto_op', '1', true);
  r := public._aprovar_consulta(nid, false);
  perform set_config('app.auto_op', '', true);
  if p_jetski is not null then
    select * into u from public.jetski_usos where bloqueio_id = (r->>'bid')::bigint and removido_em is null order by id limit 1;
    jr := case when u.id is null then jsonb_build_object('ok', false, 'erro', 'o jetski não coube na aprovação; a lancha foi lançada sem ele')
               else jsonb_build_object('ok', true, 'tempo', public.jetski_min_txt(u.minutos), 'ini', to_char(u.ini, 'HH24:MI'), 'cortesia', u.cortesia_min, 'valor', u.valor, 'sozinho', u.solo) end;
  end if;
  return r || jsonb_build_object('auto', true, 'cid', nid, 'jetski', jr);
end $function$;
revoke all on function public.lancar_reserva_com_jetski(text, date, text, integer, text, text, text, text, text, numeric, numeric, text, text, text, uuid, integer, text, boolean, boolean) from public, anon;
grant execute on function public.lancar_reserva_com_jetski(text, date, text, integer, text, text, text, text, text, numeric, numeric, text, text, text, uuid, integer, text, boolean, boolean) to authenticated, service_role;

-- Lucas: cotação com as duas tabelas (com instrutor e sozinho)
create or replace function public.jetski_cotar(p_lancha text, p_data date, p_horario text, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare adm boolean := public.e_admin(); r jsonb := '[]'::jsonb; j public.jetskis; c int; tab jsonb; m int; w record; so numeric;
begin
  if not (adm or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if exists (select 1 from public.lanchas l where l.slug = p_lancha and l.dados->>'tipo' = 'escuna') then
    return jsonb_build_object('jetskis', '[]'::jsonb, 'motivo', 'jetski só vai com lancha, não com escuna'); end if;
  w := public.jetski_janela(p_horario, p_hora_ini, p_hora_fim);
  if w.ini is null or w.fim is null then
    return jsonb_build_object('jetskis', '[]'::jsonb, 'motivo', 'jetski não vai em passeio noturno nem que passa da meia-noite'); end if;
  for j in select * from public.jetskis x where x.ativo and (adm or not x.oculto) and (x.neto_hora is not null or x.precos <> '{}'::jsonb) order by x.criado_em loop
    c := case when public.jetski_cort(j.cortesias, p_lancha) > 0 then public.jetski_cort(j.cortesias, p_lancha) else 0 end;
    tab := '[]'::jsonb;
    for m in select g from generate_series(30, 180, 30) g where public.jetski_neto(j, g, p_data) > 0 loop
      so := public.jetski_neto_x(j, m, p_data, true);
      tab := tab || jsonb_build_array(jsonb_build_object('min', m, 'tempo', public.jetski_min_txt(m), 'valor', public.jetski_valor(public.jetski_neto(j, m, p_data)),
        'valor_sozinho', public.jetski_valor(so),
        'livres', public._jetski_livres(j.id, p_data, p_lancha, p_horario, p_hora_ini, p_hora_fim, m))
        || case when c > 0 then jsonb_build_object('livres_com_cortesia', public._jetski_livres(j.id, p_data, p_lancha, p_horario, p_hora_ini, p_hora_fim, m + c)) else '{}'::jsonb end);
    end loop;
    if jsonb_array_length(tab) = 0 and c = 0 then continue; end if;
    r := r || jsonb_build_array(jsonb_build_object('id', j.id, 'nome', j.nome, 'modelo', j.modelo, 'oculto', j.oculto, 'tabela', tab,
      'cortesia_min', nullif(c, 0),
      'cortesia_livres', case when c > 0 then to_jsonb(public._jetski_livres(j.id, p_data, p_lancha, p_horario, p_hora_ini, p_hora_fim, c)) end));
  end loop;
  return jsonb_build_object('jetskis', r, 'janela', to_char(make_time((w.ini + 60) / 60, (w.ini + 60) % 60, 0), 'HH24:MI') || '-' || to_char(make_time((w.fim - 60) / 60, (w.fim - 60) % 60, 0), 'HH24:MI'),
    'regras', 'só os tempos da tabela; começa 1h depois da saída e termina 1h antes da volta; valor pago inteiro online junto com o sinal. '
      || 'valor = com instrutor (padrão: quem não tem habilitação de motonauta vai junto com o instrutor e não pilota). '
      || 'valor_sozinho = pilotar sozinho: só quem tem habilitação de motonauta e paga esse valor; sem pagar, vai com o instrutor mesmo tendo habilitação; o instrutor confere a habilitação na hora (lançar com p_jetski_sozinho=true).');
end $function$;

-- jet ski depois: as duas opções e o Pix com "sozinho"
create or replace function public.jetski_extra_opcoes(p_pedido bigint)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare x record; r jsonb := '[]'::jsonb; j public.jetskis; tab jsonb; m int; liv text[]; ab public.jetski_extras;
begin
  if not public._jetski_extra_acesso() then raise exception 'Sem acesso'; end if;
  x := public._jetski_extra_pedido(p_pedido);
  select * into ab from public.jetski_extras where pedido = p_pedido and status in ('aberto', 'pago') order by id desc limit 1;
  if x.erro is not null then
    return jsonb_build_object('pode', false, 'motivo', x.erro, 'extra', case when ab.id is not null then to_jsonb(ab) - 'pix_img' end);
  end if;
  for j in select * from public.jetskis y where y.ativo and not y.oculto and (y.neto_hora is not null or y.precos <> '{}'::jsonb) order by y.criado_em loop
    tab := '[]'::jsonb;
    for m in select g from generate_series(30, 180, 30) g where public.jetski_neto(j, g, (x.p).data) > 0 loop
      -- o horário segurado por um pedido aberto deste mesmo passeio não conta como ocupado (o cliente pode trocar a escolha)
      liv := public._jetski_livres(j.id, (x.p).data, (x.p).lancha, (x.p).horario, (x.p).hora_ini, (x.p).hora_fim, m);
      if ab.id is not null and ab.status = 'aberto' and ab.jetski = j.id then
        select coalesce(array_agg(to_char(make_time(s / 60, s % 60, 0), 'HH24:MI') order by s), '{}') into liv
          from public.jetski_janela((x.p).horario, (x.p).hora_ini, (x.p).hora_fim) w, generate_series(w.ini + 60, w.fim - 60 - m, 30) s
         where not public.jetski_choca(j.id, (x.p).data, make_time(s / 60, s % 60, 0), make_time(s / 60, s % 60, 0) + make_interval(mins => m), (x.p).lancha, ab.hold_id);
      end if;
      if coalesce(array_length(liv, 1), 0) = 0 then continue; end if;
      tab := tab || jsonb_build_array(jsonb_build_object('min', m, 'tempo', public.jetski_min_txt(m),
        'valor', public.jetski_valor(public.jetski_neto(j, m, (x.p).data)),
        'valor_sozinho', public.jetski_valor(public.jetski_neto_x(j, m, (x.p).data, true)), 'livres', to_jsonb(liv)));
    end loop;
    if jsonb_array_length(tab) = 0 then continue; end if;
    r := r || jsonb_build_array(jsonb_build_object('id', j.id, 'nome', j.nome, 'modelo', j.modelo, 'fotos', coalesce(j.fotos, '[]'::jsonb), 'tabela', tab));
  end loop;
  return jsonb_build_object('pode', jsonb_array_length(r) > 0, 'motivo', case when jsonb_array_length(r) = 0 then 'sem_livre' end,
    'pedido', (x.p).id, 'lancha', (x.p).lancha, 'data', (x.p).data, 'jetskis', r,
    'prazo', to_char(x.ini - interval '3 hours', 'YYYY-MM-DD"T"HH24:MI'),
    'extra', case when ab.id is not null then to_jsonb(ab) - 'pix_img' end,
    'regras', 'jet ski pago à parte (Pix), até 3 h antes da saída; começa 1 h depois da saída e termina 1 h antes da volta; '
      || 'valor = com instrutor da Búzios Jet Ski (sem habilitação, vai junto com o instrutor e não pilota); '
      || 'valor_sozinho = pilotar sozinho, só com habilitação de motonauta (o instrutor confere na hora); sem pagar esse valor, vai com o instrutor');
end $function$;

drop function if exists public.jetski_extra_criar(bigint, uuid, integer, text, text);
create or replace function public.jetski_extra_criar(p_pedido bigint, p_jetski uuid, p_min integer, p_ini text, p_origem text DEFAULT 'site'::text, p_sozinho boolean DEFAULT false)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare x record; j public.jetskis; ab public.jetski_extras; n numeric; a int; w record; t time; h bigint; novo bigint; ate timestamptz; tk text; so boolean := coalesce(p_sozinho, false);
begin
  if not public._jetski_extra_acesso() then raise exception 'Sem acesso'; end if;
  perform 1 from public.pedidos where id = p_pedido for update;
  x := public._jetski_extra_pedido(p_pedido);
  if x.erro is not null then raise exception 'JETSKI_DEPOIS_%', upper(x.erro); end if;
  select * into j from public.jetskis where id = p_jetski;
  if j.id is null or not j.ativo or j.oculto then raise exception 'JETSKI_INDISPONIVEL: este jet ski não está disponível.'; end if;
  n := public.jetski_neto_x(j, p_min, (x.p).data, so);
  if n is null or n <= 0 then
    if so and coalesce(public.jetski_neto(j, p_min, (x.p).data), 0) > 0 then raise exception 'JETSKI_SOZINHO: pilotar sozinho não está à venda nesse tempo.'; end if;
    raise exception 'JETSKI_TEMPO: esse tempo de jet ski não está à venda nessa data.'; end if;
  if coalesce(p_ini, '') !~ '^\d{1,2}:\d{2}' then raise exception 'JETSKI_HORARIO: escolha o horário do jet ski.'; end if;
  t := substr(p_ini, 1, 5)::time;
  w := public.jetski_janela((x.p).horario, (x.p).hora_ini, (x.p).hora_fim);
  a := extract(epoch from t)::int / 60;
  if a % 30 <> 0 or a < w.ini + 60 or a + p_min > w.fim - 60 then
    raise exception 'JETSKI_JANELA: o jet ski começa 1 h depois da saída e termina 1 h antes da volta (início de 30 em 30 min).'; end if;
  -- troca de escolha: o pedido aberto anterior sai (solta o horário); pedido já pago: não cria outro
  select * into ab from public.jetski_extras where pedido = p_pedido and status in ('aberto', 'pago') order by id desc limit 1 for update;
  if ab.status = 'pago' then raise exception 'JETSKI_DEPOIS_JA_TEM'; end if;
  if ab.id is not null then
    if ab.asaas_id is not null then raise exception 'JETSKI_DEPOIS_PAGANDO: já tem um Pix do jet ski gerado; pague esse ou espere ele vencer.'; end if;
    update public.jetski_usos set removido_em = now() where id = ab.hold_id and removido_em is null;
    update public.jetski_extras set status = 'cancelado' where id = ab.id;
  end if;
  ate := least(now() + interval '30 minutes', (x.ini - interval '2 hours') at time zone 'America/Sao_Paulo');
  begin
    insert into public.jetski_usos (jetski, data, ini, fim, tipo, lancha, bloqueio_id, minutos, valor, neto, obs, solo)
      values (j.id, (x.p).data, t, t + make_interval(mins => p_min), 'uso', (x.p).lancha, (x.p).bloqueio_id, p_min,
              public.jetski_valor(n), n, 'jet ski depois: esperando o Pix', so)
      returning id into h;
  exception when raise_exception then
    raise exception 'JETSKI_OCUPADO: esse jet ski acabou de ser reservado nesse horário. Escolha outro horário ou outro jet ski.';
  end;
  insert into public.jetski_extras (pedido, jetski, jetski_min, jetski_ini, valor, neto, origem, hold_id, pagar_ate, solo)
    values (p_pedido, j.id, p_min, t, public.jetski_valor(n), n, left(coalesce(p_origem, 'site'), 20), h, ate, so)
    returning id into novo;
  update public.jetski_usos set obs = 'jet ski depois #' || novo || ': esperando o Pix' where id = h;
  select c.token into tk from public.pagamentos_pp c where c.pedido = p_pedido;
  return jsonb_build_object('ok', true, 'id', novo, 'jetski', j.nome, 'modelo', j.modelo, 'tempo', public.jetski_min_txt(p_min), 'sozinho', so,
    'inicio', to_char(t, 'HH24:MI'), 'fim', to_char(t + make_interval(mins => p_min), 'HH24:MI'), 'valor', public.jetski_valor(n),
    'pagar_ate', ate, 'link', case when tk is not null then 'https://www.lanchaembuzios.com.br/pagar/?p=' || p_pedido || '&k=' || tk end);
end $function$;
revoke all on function public.jetski_extra_criar(bigint, uuid, integer, text, text, boolean) from public, anon;
grant execute on function public.jetski_extra_criar(bigint, uuid, integer, text, text, boolean) to authenticated, service_role;

create or replace function public.jetski_extra_pago(p_id bigint)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare u public.jetski_extras; p public.pedidos;
begin
  if coalesce(auth.role(), '') <> 'service_role' and session_user not in ('postgres', 'supabase_admin') then raise exception 'Sem acesso'; end if;
  select * into u from public.jetski_extras where id = p_id for update;
  if u.id is null then return jsonb_build_object('erro', 'extra'); end if;
  if u.status = 'pago' then return jsonb_build_object('ok', true, 'ja', true); end if;
  select * into p from public.pedidos where id = u.pedido for update;
  -- venceu/cancelado (horário solto) ou o pedido mudou: registra o pagamento para devolver; não entra na reserva
  if u.status <> 'aberto' or p.status <> 'aprovado' or p.jetski is not null
     or not exists (select 1 from public.jetski_usos x where x.id = u.hold_id and x.removido_em is null) then
    update public.jetski_extras set pago_em = coalesce(pago_em, now()) where id = u.id;
    if u.status = 'aberto' then
      update public.jetski_usos set removido_em = now() where id = u.hold_id and removido_em is null;
      update public.jetski_extras set status = 'cancelado' where id = u.id;
    end if;
    return jsonb_build_object('ok', true, 'aviso', 'devolver', 'status', u.status);
  end if;
  update public.jetski_extras set status = 'pago', pago_em = coalesce(pago_em, now()) where id = u.id;
  begin
    -- o horário segurado vira o uso do pedido (o gatilho do pedido atualiza esta mesma linha)
    update public.jetski_usos set pedido_id = u.pedido, obs = 'jet ski depois #' || u.id where id = u.hold_id;
    update public.pedidos set jetski = u.jetski, jetski_min = u.jetski_min, jetski_ini = u.jetski_ini, jetski_cortesia = null, jetski_solo = coalesce(u.solo, false), atualizado_em = now() where id = u.pedido;
    -- valor combinado no Pix (o dono pode ter mexido no preço nesses minutos)
    update public.pedidos set jetski_valor = u.valor, jetski_neto = u.neto where id = u.pedido;
  exception when others then
    raise warning 'jetski_extra_pago %: %', u.id, sqlerrm;
    return jsonb_build_object('ok', true, 'aviso', 'conferir', 'erro_banco', left(sqlerrm, 160));
  end;
  return jsonb_build_object('ok', true);
end $function$;

-- troca por jet ski quebrado: compara o preço com instrutor (o "sozinho" é igual em todos e continua no pedido)
create or replace function public._jetski_troca_lista(p public.pedidos)
 returns table(id uuid, nome text, modelo text, neto numeric, superior boolean)
 language sql stable security definer set search_path to 'public'
as $function$
  with base as (select case when coalesce(p.jetski_solo, false) then coalesce(public.jetski_neto(j0, p.jetski_min, p.data), 0)
                            else coalesce(p.jetski_neto, public.jetski_neto(j0, p.jetski_min, p.data), 0) end as neto0
                  from public.jetskis j0 where j0.id = p.jetski),
       uso as (select u.id from public.jetski_usos u where u.pedido_id = p.id and u.removido_em is null limit 1)
  select j.id, j.nome, j.modelo, public.jetski_neto(j, p.jetski_min, p.data), public.jetski_neto(j, p.jetski_min, p.data) > b.neto0 + 0.005
    from public.jetskis j, base b
   where j.id <> p.jetski and j.ativo and not j.oculto and p.jetski_min is not null
     and public.jetski_neto(j, p.jetski_min, p.data) >= b.neto0 - 0.005
     and (not coalesce(p.jetski_solo, false) or public.jetski_neto_x(j, p.jetski_min, p.data, true) > 0)
     and not public.jetski_choca(j.id, p.data, p.jetski_ini, p.jetski_ini + make_interval(mins => p.jetski_min + coalesce(p.jetski_cortesia, 0)), p.lancha, (select id from uso))
   order by public.jetski_neto(j, p.jetski_min, p.data), j.criado_em
$function$;
revoke all on function public._jetski_troca_lista(public.pedidos) from public, anon, authenticated;

-- (as funções de servidor continuam com permissão do service_role)
grant execute on function public.jetski_extra_opcoes(bigint) to authenticated, service_role;
grant execute on function public.jetski_extra_pago(bigint) to service_role;
grant execute on function public.jetski_cotar(text, date, text, text, text) to authenticated, service_role;
