-- publicar: auto
-- Manhã mais cedo quando a tarde foi vendida começando entre 13h e 14h (Rodrigo 2026-12-04, Midas 28/12 13h-17h).
-- Regra: lancha de parceiro (nunca a Miss Bardot) com a tarde já vendida em horário fora do padrão, começando
-- entre 13h e 13h59, e sem outra manhã/dia no dia: a manhã de 4 horas continua à venda, terminando quando a tarde
-- começa (13h-17h -> manhã 9h-13h). 9h é o início mais cedo. Em qualquer outro caso nada muda (manhã 10h-14h).
-- Vale igual para painel, vendedor, site e Lucas (janela_livre, periodos_ajustados, gatilho do horário real).
-- Sem dado de cliente; idempotente.

-- janela da manhã cedo (ou null quando a regra não vale). p_ignorar = o próprio passeio
create or replace function public._manha_cedo(p_lancha text, p_data date, p_ignorar bigint default null)
returns int4range language sql stable security definer set search_path = public as $$
  select int4range(s - 240, s) from (
    select min(public._hm_min(a.hora_ini)) s
      from public.bloqueios b join public.anotacoes a on a.bloqueio_id = b.id
     where b.lancha = p_lancha and b.data = p_data and b.revenda is null and b.horario = 'tarde'
       and b.id is distinct from p_ignorar and public._hm_min(a.hora_fim) is not null
  ) t
  where p_lancha <> 'miss-bardot' and t.s >= 780 and t.s < 840
    and not exists (select 1 from public.bloqueios o where o.lancha = p_lancha and o.data = p_data and o.revenda is null
                     and o.horario in ('manha', 'dia') and o.id is distinct from p_ignorar)
$$;
revoke all on function public._manha_cedo(text, date, bigint) from public, anon, authenticated;

-- janela que um passeio ocupa/ocuparia: horário anotado; sem ele, tarde deslocada para frente (manhã atrasada)
-- ou, agora, manhã adiantada (tarde vendida começando entre 13h e 14h)
create or replace function public._janela_pedida(p_lancha text, p_data date, p_horario text, p_hi text, p_hf text, p_ignorar bigint default null)
returns int4range language plpgsql stable security definer set search_path = public as $$
declare fim int; j int4range;
begin
  if (public._hm_min(p_hi) is not null and public._hm_min(p_hf) is not null) or p_horario is null or p_horario not in ('tarde', 'manha') then
    return public._janela_min(p_horario, p_hi, p_hf);
  end if;
  if p_horario = 'manha' then
    j := public._manha_cedo(p_lancha, p_data, p_ignorar);
    return coalesce(j, public._janela_min(p_horario, p_hi, p_hf));
  end if;
  select max(upper(public._janela_min(b.horario, a.hora_ini, a.hora_fim))) into fim
    from public.bloqueios b left join public.anotacoes a on a.bloqueio_id = b.id
   where b.lancha = p_lancha and b.data = p_data and b.revenda is null and b.horario = 'manha' and b.id is distinct from p_ignorar;
  if fim > 840 and fim <= 900 then return int4range(fim, fim + 240); end if;
  return public._janela_min(p_horario, p_hi, p_hf);
end $$;
revoke all on function public._janela_pedida(text, date, text, text, text, bigint) from public, anon, authenticated;

-- gatilho do horário real: manhã sem horário nessa situação já nasce com o horário adiantado (como a tarde deslocada)
create or replace function public.tg_anotacao_horario_real()
returns trigger language plpgsql security definer set search_path = public as $$
declare b public.bloqueios%rowtype; j int4range; hoje date := (now() at time zone 'America/Sao_Paulo')::date; agora int;
begin
  select * into b from public.bloqueios where id = new.bloqueio_id;
  if b.id is null or b.revenda is not null or b.data < hoje then return new; end if;
  -- upsert de edição do painel (POST merge-duplicates) roda primeiro o ramo INSERT: quem confere é o gatilho de UPDATE que vem em seguida
  if tg_op = 'INSERT' and exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then return new; end if;
  if tg_op = 'INSERT' and b.horario in ('tarde', 'manha') and (public._hm_min(new.hora_ini) is null or public._hm_min(new.hora_fim) is null) then
    j := public._janela_pedida(b.lancha, b.data, b.horario, null, null, b.id);
    if j is not null and j <> public._janela_min(b.horario, null, null) then
      new.hora_ini := to_char(make_time(lower(j) / 60, lower(j) % 60, 0), 'HH24:MI');
      new.hora_fim := to_char(make_time((upper(j) / 60) % 24, upper(j) % 60, 0), 'HH24:MI');
    end if;
  end if;
  if tg_op = 'UPDATE' then
    if new.hora_ini is not distinct from old.hora_ini and new.hora_fim is not distinct from old.hora_fim then return new; end if;
    agora := extract(hour from now() at time zone 'America/Sao_Paulo')::int * 60 + extract(minute from now() at time zone 'America/Sao_Paulo')::int;
    if b.data = hoje and lower(public._janela_pedida(b.lancha, b.data, b.horario, old.hora_ini, old.hora_fim, b.id)) <= agora then
      return new;
    end if;
  end if;
  if public._choca_janela(b.lancha, b.data, b.horario, new.hora_ini, new.hora_fim, b.id) then
    j := public._janela_pedida(b.lancha, b.data, b.horario, new.hora_ini, new.hora_fim, b.id);
    raise exception 'O horário das % às % cruza outra reserva da lancha % nesse dia',
      to_char(make_time((lower(j) / 60) % 24, lower(j) % 60, 0), 'HH24:MI'),
      to_char(make_time((upper(j) / 60) % 24, upper(j) % 60, 0), 'HH24:MI'), b.lancha
      using errcode = '23P01';
  end if;
  return new;
end $$;
revoke all on function public.tg_anotacao_horario_real() from public, anon, authenticated;

-- site e catálogo do Lucas: a manhã adiantada aparece como período ajustado (o site mostra "9h às 13h" e o pedido
-- do cliente já nasce com esse horário pelo pedido_oferta). periodos_extra deixa de marcar essa manhã como ocupada.
create or replace function public.periodos_ajustados()
returns table(lancha text, data date, horario text, hora_ini text, hora_fim text)
language sql stable security definer set search_path = public as $$
  select b.lancha::text, b.data, x.h, to_char(x.i, 'HH24:MI'), to_char(x.f, 'HH24:MI')
  from public.bloqueios b
  join public.anotacoes a on a.bloqueio_id = b.id
  cross join lateral (select substr(a.hora_ini, 1, 5)::time ti, substr(a.hora_fim, 1, 5)::time tf) t
  cross join lateral (
    select 'tarde'::text h, t.tf i, t.tf + interval '4 hours' f
     where b.horario = 'manha' and t.tf > time '14:00' and t.tf <= time '15:00'
  ) x
  where b.data >= (now() at time zone 'America/Sao_Paulo')::date
    and b.revenda is null
    and b.horario = 'manha'
    and a.hora_ini ~ '^\d{1,2}:\d{2}' and a.hora_fim ~ '^\d{1,2}:\d{2}'
    and not exists (select 1 from public.bloqueios o where o.lancha = b.lancha and o.data = b.data and o.horario in (x.h, 'dia'))
  union all
  select d.lancha::text, d.data, 'manha'::text,
         to_char(make_time(lower(j) / 60, lower(j) % 60, 0), 'HH24:MI'), to_char(make_time(upper(j) / 60, upper(j) % 60, 0), 'HH24:MI')
  from (select distinct b.lancha, b.data from public.bloqueios b join public.anotacoes a on a.bloqueio_id = b.id
         where b.data >= (now() at time zone 'America/Sao_Paulo')::date and b.revenda is null and b.horario = 'tarde'
           and a.hora_ini ~ '^\s*13:\d{2}' and a.hora_fim ~ '^\s*\d{1,2}:\d{2}' and b.lancha <> 'miss-bardot') d
  cross join lateral (select public._manha_cedo(d.lancha, d.data, null) j) m
  where m.j is not null
$$;

-- pedido pelo link de vendedor sem horário combinado: usa o horário ajustado do dia (antes ficava sem horário)
create or replace function public.pedido_oferta()
returns trigger language plpgsql security definer set search_path = public as $$
declare o public.ofertas%rowtype; cod text;
begin
  if public.e_admin() or coalesce(auth.role(), '') = 'service_role' then return new; end if;
  if tg_op = 'UPDATE' then
    new.oferta := old.oferta; new.hora_ini := old.hora_ini; new.hora_fim := old.hora_fim;
    return new;
  end if;
  new.hora_ini := null; new.hora_fim := null;
  if new.oferta is not null then
    select * into o from public.ofertas where id = new.oferta and lancha = new.lancha and data = new.data and horario = new.horario;
    if not found then new.oferta := null; end if;
  end if;
  if new.oferta is null or o.hora_ini is null or o.hora_fim is null then
    select j.hora_ini, j.hora_fim into new.hora_ini, new.hora_fim
      from public.periodos_ajustados() j where j.lancha = new.lancha::text and j.data = new.data and j.horario = new.horario limit 1;
  else
    new.hora_ini := o.hora_ini; new.hora_fim := o.hora_fim;
  end if;
  if new.oferta is null then return new; end if;
  if o.valor > 0 then new.preco_base := o.valor; new.preco_cliente := null; end if;
  if o.vendedor is not null and o.comissao is not null
     and not exists (select 1 from public.cliente_vendedor cv where cv.cliente = new.cliente and cv.ate > now() and cv.vendedor <> o.vendedor) then
    select codigo into cod from public.vendedores where user_id = o.vendedor and ativo;
    if cod is not null then
      new.vendedor_cod := cod;
      if new.preco_base > 0 then new.preco_cliente := new.preco_base + o.comissao; end if;
    end if;
  end if;
  return new;
end $$;

-- vendedor lançando pelo painel: manhã nessa situação sai com o horário adiantado (antes forçava 10h-14h e o dono não conseguia aprovar)
create or replace function public.lancar_pedido_vendedor(p_lancha text, p_data date, p_horario text, p_pessoas integer, p_nome text, p_tel text, p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_valor numeric DEFAULT NULL::numeric, p_comissao numeric DEFAULT NULL::numeric, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare nid bigint; vd public.vendedores%rowtype; dig text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g'); v numeric; com numeric; tet numeric;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date; em text := lower(trim(coalesce(p_email,''))); jc int4range;
begin
  select * into vd from public.vendedores where user_id = auth.uid() and ativo;
  if vd.user_id is null or coalesce(vd.parceiro, false) then raise exception 'Só vendedor pode lançar pedido'; end if;
  if length(trim(coalesce(p_nome,''))) < 5 or position(' ' in trim(p_nome)) = 0 or length(p_nome) > 120 then raise exception 'Escreva nome e sobrenome do cliente'; end if;
  if length(dig) < 10 or length(dig) > 16 then raise exception 'WhatsApp do cliente inválido'; end if;
  -- e-mail opcional (2026-11-04): o vendedor manda o link pelo WhatsApp dele
  if em <> '' and (em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(em) > 200) then raise exception 'E-mail do cliente inválido'; end if;
  if p_data < hoje or p_data > hoje + 730 then raise exception 'Data inválida'; end if;
  if not exists (select 1 from public.lanchas where slug = p_lancha) then raise exception 'Lancha não existe'; end if;
  if not public._horario_ok(coalesce(p_horario,''), p_data) then raise exception 'Horário inválido'; end if;
  if p_pessoas is null or p_pessoas < 1 or p_pessoas > public._capacidade(p_lancha) then raise exception 'Pessoas acima da capacidade da lancha (%)', public._capacidade(p_lancha); end if;
  if length(coalesce(p_embarque,'')) > 120 or length(coalesce(p_obs,'')) > 300 then raise exception 'Texto longo demais'; end if;
  if (p_hora_ini is null) <> (p_hora_fim is null) or (p_hora_ini is not null and not (public._hora_ok(p_hora_ini) and public._hora_ok(p_hora_fim) and p_hora_fim > p_hora_ini)) then
    raise exception 'Confira a hora de entrada e de saída'; end if;
  if exists (select 1 from public.bloqueios x where x.lancha = p_lancha and x.data = p_data and x.revenda is null and public.choca_horario(x.horario, p_horario)) then
    raise exception 'Esse horário já está ocupado nessa lancha'; end if;
  -- vendedor só vende no horário padrão (Rodrigo 2026-11-04): 4h = 10h-14h ou 14h-18h, 7h = 10h-17h
  p_hora_ini := case p_horario when 'manha' then '10:00' when 'tarde' then '14:00' when 'dia' then '10:00' else null end;
  p_hora_fim := case p_horario when 'manha' then '14:00' when 'tarde' then '18:00' when 'dia' then '17:00' else null end;
  -- exceção (Rodrigo 2026-12-04): tarde vendida começando entre 13h e 14h libera a manhã adiantada (ex.: 9h-13h)
  if p_horario = 'manha' then jc := public._manha_cedo(p_lancha, p_data, null); end if;
  if jc is not null then
    p_hora_ini := to_char(make_time(lower(jc) / 60, lower(jc) % 60, 0), 'HH24:MI');
    p_hora_fim := to_char(make_time(upper(jc) / 60, upper(jc) % 60, 0), 'HH24:MI');
  end if;
  v := public.preco_tabela(p_lancha, p_data, p_horario);
  if v is null or v <= 0 then raise exception 'Essa lancha não tem preço de tabela nesse dia. Fale com a Búzios Lanchas'; end if;
  com := round(coalesce(p_comissao, 0)); tet := public._teto_comissao_manual(v);
  if com < 0 or com > tet then raise exception 'A comissão vai de R$ 0 até R$ % (no máximo R$ 1.500 e 30%% do valor)', tet; end if;
  if (select count(*) from public.consultas where criado_por = auth.uid() and criado_em > now() - interval '1 day') >= 20 then raise exception 'Limite de pedidos do dia'; end if;
  insert into public.consultas (chamou, wa_resposta_em, criado_por, vendedor, comissao_vend, lancha, data, horario, pessoas, embarque, nome, telefone, email, lang,
                                valor, hora_ini, hora_fim, obs)
    values (true, now(), auth.uid(), auth.uid(), com, p_lancha, p_data, p_horario, p_pessoas, nullif(trim(coalesce(p_embarque,'')),''), trim(p_nome), trim(p_tel),
            em, case when p_lang in ('pt','en','es') then p_lang else 'pt' end,
            v + com, p_hora_ini, p_hora_fim, nullif(trim(coalesce(p_obs,'')),''))
    returning id into nid;
  return nid;
end $function$;

-- Conferir:
-- select * from public.janela_livre('midas', '2026-12-28', 'manha');   -- livre, 09:00, 13:00
-- select * from public.periodos_ajustados() where horario = 'manha';
