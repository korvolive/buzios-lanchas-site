-- publicar: auto
-- Rodrigo 2026-12-09: cada vendedor vende só em Búzios por padrão; o administrador escolhe, no perfil
-- do vendedor, em quais outras cidades ele pode vender (ex.: Angra dos Reis, no Bordazul).
-- A coluna vendedores.cidades já existe (2026-11-03, padrão {buzios}). Aqui:
--  1) definir_cidades_vendedor aceita qualquer cidade da tabela cidades (antes só buzios/cabo-frio/arraial/todas);
--  2) _vendedor_vende_lancha(): a lancha é de uma cidade liberada para o vendedor (ou é dele mesmo, dono-vendedor);
--  3) oferta_vendedor e lancar_pedido_vendedor recusam lancha de cidade não liberada (a trava não fica só na tela).
-- 'todas' (global, antigo) continua valendo para quem já tiver, mas não pode mais ser escolhido.
-- Idempotente: create or replace.

create or replace function public._vendedor_vende_lancha(p_uid uuid, p_lancha text)
 returns boolean language sql stable security definer set search_path to 'public' as $f$
  select exists (
    select 1 from vendedores v
    where v.user_id = p_uid
      and ('todas' = any(v.cidades)
           or coalesce(nullif((select l.dados->>'cidade' from lanchas l where l.slug = p_lancha), ''), 'buzios') = any(v.cidades)
           or exists (select 1 from donos d where d.user_id = p_uid and d.lancha = p_lancha)))
$f$;
revoke all on function public._vendedor_vende_lancha(uuid, text) from public, anon, authenticated;

create or replace function public.definir_cidades_vendedor(uid uuid, c text[])
 returns text[] language plpgsql security definer set search_path to 'public' as $function$
begin
  if not e_admin() then raise exception 'so_admin'; end if;
  select array_agg(distinct x order by x) into c from unnest(c) x where x is not null;
  if c is null or cardinality(c) = 0 or cardinality(c) > 30
     or exists (select 1 from unnest(c) x where not exists (select 1 from cidades where slug = x)) then
    raise exception 'cidade_invalida'; end if;
  update vendedores set cidades = c where user_id = uid;
  if not found then raise exception 'nao_e_vendedor'; end if;
  return c;
end $function$;
revoke all on function public.definir_cidades_vendedor(uuid, text[]) from public, anon;
grant execute on function public.definir_cidades_vendedor(uuid, text[]) to authenticated;

create or replace function public.oferta_vendedor(lancha text, data date, horario text, pessoas integer, comissao numeric)
 returns uuid language plpgsql security definer set search_path to 'public' as $function$
declare v public.vendedores%rowtype; novo uuid; pr numeric;
begin
  select * into v from public.vendedores where user_id = auth.uid() and ativo;
  if v.user_id is null then raise exception 'vendedor'; end if;
  -- cidade liberada para este vendedor (Rodrigo 2026-12-09)
  if not public._vendedor_vende_lancha(v.user_id, oferta_vendedor.lancha) then raise exception 'cidade'; end if;
  if data < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'data'; end if;
  if horario not in ('manha','tarde','dia','noite') then raise exception 'horario'; end if;
  pr := public.preco_tabela(oferta_vendedor.lancha, oferta_vendedor.data, oferta_vendedor.horario);
  if pr > 0 then pr := public._teto_comissao_manual(pr); else pr := 1500; end if; -- teto da comissão (sem preço de tabela: R$ 1.500)
  if comissao is null or comissao < 0 or comissao > pr then raise exception 'comissao'; end if;
  if (select count(*) from public.ofertas o where o.vendedor = v.user_id and o.criado_em > now() - interval '1 day') >= 200 then raise exception 'muitos'; end if;
  insert into public.ofertas (lancha, data, horario, pessoas, valor, criado_por, vendedor, comissao)
    values (oferta_vendedor.lancha, oferta_vendedor.data, oferta_vendedor.horario, nullif(oferta_vendedor.pessoas, 0), null, v.user_id, v.user_id, round(oferta_vendedor.comissao))
    returning id into novo;
  return novo;
end $function$;

create or replace function public.lancar_pedido_vendedor(p_lancha text, p_data date, p_horario text, p_pessoas integer, p_nome text, p_tel text, p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_valor numeric DEFAULT NULL::numeric, p_comissao numeric DEFAULT NULL::numeric, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text)
 returns bigint language plpgsql security definer set search_path to 'public' as $function$
declare nid bigint; vd public.vendedores%rowtype; dig text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g'); v numeric; com numeric; tet numeric;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date; em text := lower(trim(coalesce(p_email,''))); jc int4range;
begin
  select * into vd from public.vendedores where user_id = auth.uid() and ativo;
  if vd.user_id is null then raise exception 'Só vendedor pode lançar pedido'; end if;
  if length(trim(coalesce(p_nome,''))) < 5 or position(' ' in trim(p_nome)) = 0 or length(p_nome) > 120 then raise exception 'Escreva nome e sobrenome do cliente'; end if;
  if length(dig) < 10 or length(dig) > 16 then raise exception 'WhatsApp do cliente inválido'; end if;
  -- e-mail opcional (2026-11-04): o vendedor manda o link pelo WhatsApp dele
  if em <> '' and (em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(em) > 200) then raise exception 'E-mail do cliente inválido'; end if;
  if p_data < hoje or p_data > hoje + 730 then raise exception 'Data inválida'; end if;
  if not exists (select 1 from public.lanchas where slug = p_lancha) then raise exception 'Lancha não existe'; end if;
  -- cidade liberada para este vendedor (Rodrigo 2026-12-09)
  if not public._vendedor_vende_lancha(vd.user_id, p_lancha) then raise exception 'Essa embarcação é de uma cidade em que você não vende. Fale com a Búzios Lanchas'; end if;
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
