-- publicar: auto
-- 10/12/2026 (Rodrigo "faz!" 11:58Z): o Lucas (ponte /dados-cliente | /atualizar-cliente) grava nome/e-mail/telefone que o cliente mandou
-- DEPOIS do lancamento. So pre-reserva SEM sinal e sem comprovante (anotacoes+convites nao resgatados) ou consulta do operador ainda aberta.
-- Nunca envia mensagem. Pedido (pedidos) nao tem nome/e-mail: quem abre o link herda do convite.
create or replace function public.atualizar_cliente_operador(
  p_bid bigint default null, p_cid bigint default null, p_tel text default null,
  p_nome text default null, p_email text default null, p_tel_novo text default null,
  p_email_sobrescrever boolean default false, p_modo text default 'rota', p_simular boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public' as $f$
declare
  hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  d8 text := right(regexp_replace(coalesce(p_tel,''), '\D', '', 'g'), 8);
  nn text := nullif(btrim(regexp_replace(coalesce(p_nome,''), '\s+', ' ', 'g')), '');
  em text := nullif(lower(btrim(coalesce(p_email,''))), '');
  tn text := nullif(btrim(coalesce(p_tel_novo,'')), '');
  tnd text := regexp_replace(coalesce(p_tel_novo,''), '\D', '', 'g');
  palavras int; an record; bl record; cs record; cv record; mud jsonb := '[]'::jsonb; antes jsonb; depois jsonb;
  novo_nome text; novo_email text; novo_tel text; ped jsonb;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if (p_bid is null) = (p_cid is null) then raise exception 'Informe a pre-reserva (p_bid) ou a consulta (p_cid)'; end if;
  if length(d8) < 8 then raise exception 'Telefone do cliente obrigatorio'; end if;
  if p_modo not in ('rota','auto') then raise exception 'Modo invalido'; end if;
  if nn is not null then
    if length(nn) < 2 or length(nn) > 120 or nn !~ '^[[:alpha:]][[:alpha:]''’ .-]*$' or nn ~* 'whatsapp' then raise exception 'Nome invalido'; end if;
    palavras := array_length(regexp_split_to_array(nn, ' '), 1);
  end if;
  if em is not null and (em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(em) > 200) then raise exception 'E-mail do cliente invalido'; end if;
  if tn is not null then
    if p_modo <> 'rota' then raise exception 'Telefone novo so pela rota'; end if;
    if length(tnd) < 10 or length(tnd) > 16 then raise exception 'WhatsApp do cliente invalido'; end if;
  end if;
  if nn is null and em is null and tn is null then raise exception 'Nada para atualizar'; end if;

  if p_bid is not null then
    select * into an from public.anotacoes where bloqueio_id = p_bid for update;
    select * into bl from public.bloqueios where id = p_bid;
    if an.bloqueio_id is null or bl.id is null then raise exception 'Pre-reserva nao encontrada'; end if;
    if right(regexp_replace(coalesce(an.telefone,''), '\D', '', 'g'), 8) <> d8 then raise exception 'O telefone nao e o desta pre-reserva'; end if;
    if an.origem is distinct from 'buzios' or coalesce(an.valor,0) <= 0 then raise exception 'Nao e pre-reserva do site/Lucas'; end if;
    if coalesce(an.sinal,0) <> 0 or an.comprovante is not null then raise exception 'Pre-reserva com sinal ou comprovante: fica com a equipe'; end if;
    if bl.data < hoje then raise exception 'A data do passeio ja passou'; end if;
    if exists (select 1 from public.pedidos p where p.bloqueio_id = p_bid and (p.status = 'aprovado' or p.comprovante is not null)) then raise exception 'Pedido ja pago ou aprovado: fica com a equipe'; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'status', p.status, 'conta_ligada', p.cliente is not null)), '[]'::jsonb) into ped from public.pedidos p where p.bloqueio_id = p_bid;
    antes := jsonb_build_object('nome', an.cliente, 'telefone', an.telefone,
      'convites', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'email', c.email, 'resgatado', c.resgatado_em is not null) order by c.id), '[]'::jsonb) from public.convites c where c.bloqueio_id = p_bid));
    novo_nome := public._dados_cliente_nome(an.cliente, nn, palavras, p_modo);
    novo_tel := case when tn is not null and public._tel_padrao(tn) is distinct from public._tel_padrao(an.telefone) then tn end;
    if novo_nome is not null then mud := mud || jsonb_build_object('campo', 'anotacoes.cliente', 'de', an.cliente, 'para', novo_nome); end if;
    if novo_tel is not null then mud := mud || jsonb_build_object('campo', 'anotacoes.telefone', 'de', an.telefone, 'para', novo_tel); end if;
    if not p_simular and (novo_nome is not null or novo_tel is not null) then
      update public.anotacoes set cliente = coalesce(novo_nome, cliente), telefone = coalesce(novo_tel, telefone), atualizado_em = now() where bloqueio_id = p_bid;
    end if;
    for cv in select * from public.convites c where c.bloqueio_id = p_bid and c.resgatado_em is null for update loop
      novo_nome := public._dados_cliente_nome(cv.nome, nn, palavras, p_modo);
      novo_email := case when em is not null and em is distinct from lower(coalesce(cv.email,'')) and (nullif(btrim(coalesce(cv.email,'')),'') is null or cv.email ilike '%@sem-email.lanchaembuzios.com.br' or (p_email_sobrescrever and p_modo = 'rota')) then em end;
      novo_tel := case when tn is not null and public._tel_padrao(tn) is distinct from public._tel_padrao(cv.telefone) then tn end;
      if novo_nome is not null then mud := mud || jsonb_build_object('campo', 'convites.nome', 'id', cv.id, 'de', cv.nome, 'para', novo_nome); end if;
      if novo_email is not null then mud := mud || jsonb_build_object('campo', 'convites.email', 'id', cv.id, 'de', cv.email, 'para', novo_email); end if;
      if novo_tel is not null then mud := mud || jsonb_build_object('campo', 'convites.telefone', 'id', cv.id, 'de', cv.telefone, 'para', novo_tel); end if;
      if not p_simular and (novo_nome is not null or novo_email is not null or novo_tel is not null) then
        update public.convites set nome = coalesce(novo_nome, nome), email = coalesce(novo_email, email),
               telefone = coalesce(novo_tel, telefone), tel_dig = case when novo_tel is not null then tnd else tel_dig end where id = cv.id;
      end if;
    end loop;
    return jsonb_build_object('ok', true, 'simulado', p_simular, 'alvo', 'pre_reserva', 'bloqueio_id', p_bid, 'lancha', bl.lancha, 'data', bl.data,
      'antes', antes, 'mudancas', mud, 'pedidos', ped);
  end if;

  select * into cs from public.consultas where id = p_cid for update;
  if cs.id is null then raise exception 'Consulta nao encontrada'; end if;
  if right(regexp_replace(coalesce(cs.telefone,''), '\D', '', 'g'), 8) <> d8 then raise exception 'O telefone nao e o desta consulta'; end if;
  if cs.criado_por is null then raise exception 'Consulta do site (nao lancada): nada a atualizar'; end if;
  if cs.recusada_em is not null or cs.virou_pedido_em is not null then raise exception 'Consulta ja recusada ou aprovada'; end if;
  if cs.data < hoje then raise exception 'A data do passeio ja passou'; end if;
  novo_nome := public._dados_cliente_nome(cs.nome, nn, palavras, p_modo);
  novo_email := case when em is not null and em is distinct from lower(coalesce(cs.email,'')) and (nullif(btrim(coalesce(cs.email,'')),'') is null or cs.email ilike '%@sem-email.lanchaembuzios.com.br' or (p_email_sobrescrever and p_modo = 'rota')) then em end;
  novo_tel := case when tn is not null and public._tel_padrao(tn) is distinct from public._tel_padrao(cs.telefone) then tn end;
  if novo_nome is not null then mud := mud || jsonb_build_object('campo', 'consultas.nome', 'de', cs.nome, 'para', novo_nome); end if;
  if novo_email is not null then mud := mud || jsonb_build_object('campo', 'consultas.email', 'de', cs.email, 'para', novo_email); end if;
  if novo_tel is not null then mud := mud || jsonb_build_object('campo', 'consultas.telefone', 'de', cs.telefone, 'para', novo_tel); end if;
  if not p_simular and (novo_nome is not null or novo_email is not null or novo_tel is not null) then
    update public.consultas set nome = coalesce(novo_nome, nome), email = coalesce(novo_email, email), telefone = coalesce(novo_tel, telefone) where id = p_cid;
  end if;
  return jsonb_build_object('ok', true, 'simulado', p_simular, 'alvo', 'consulta', 'consulta_id', p_cid, 'lancha', cs.lancha, 'data', cs.data,
    'antes', jsonb_build_object('nome', cs.nome, 'email', cs.email, 'telefone', cs.telefone), 'mudancas', mud, 'pedidos', '[]'::jsonb);
end $f$;

-- regra do nome: devolve o nome novo ou null (nao troca).
-- perfil = atual vazio ou "Nome (WhatsApp)". 2+ palavras: rota troca sempre que diferente; auto so troca nome de perfil.
-- 1 palavra: so troca nome de perfil e se nao for a mesma palavra do perfil.
create or replace function public._dados_cliente_nome(p_atual text, p_novo text, p_palavras int, p_modo text)
returns text language plpgsql immutable set search_path to 'public' as $g$
declare perfil boolean := nullif(btrim(coalesce(p_atual,'')),'') is null or p_atual ~* '\(whatsapp\)\s*$';
        base text := lower(btrim(regexp_replace(coalesce(p_atual,''), '\s*\(whatsapp\)\s*$', '', 'i')));
begin
  if p_novo is null or lower(p_novo) = lower(btrim(coalesce(p_atual,''))) then return null; end if;
  if p_palavras >= 2 then return case when perfil or p_modo = 'rota' then p_novo end; end if;
  if perfil and lower(p_novo) <> base then return p_novo; end if;
  return null;
end $g$;

revoke all on function public.atualizar_cliente_operador(bigint,bigint,text,text,text,text,boolean,text,boolean) from public, anon;
grant execute on function public.atualizar_cliente_operador(bigint,bigint,text,text,text,text,boolean,text,boolean) to authenticated;
revoke all on function public._dados_cliente_nome(text,text,int,text) from public, anon;
