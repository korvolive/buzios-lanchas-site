-- publicar: auto
-- 13/12/2026 (caso Hugo Agorreca, pedido 282): nome/e-mail chegam DEPOIS do sinal pago. Antes: 409 "fica com a equipe" e nada era gravado.
-- So nome e e-mail. NUNCA valor, sinal, data, lancha, horario, telefone nem e-mail de login (auth.users fica como esta: e-mail sem prova
-- nao vira login). Nome: so troca nome de perfil ("X (WhatsApp)"/vazio) ou completa o mesmo primeiro nome ("Hugo" -> "Hugo Agorreca").
-- E-mail: so onde esta vazio ou provisorio (@sem-email). Grava anotacoes.cliente, convites (inclusive ja resgatado) e clientes.nome da conta do pedido.
create or replace function public.atualizar_cliente_pago_operador(p_bid bigint, p_tel text, p_nome text default null, p_email text default null, p_simular boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  d8 text := right(regexp_replace(coalesce(p_tel,''), '\D', '', 'g'), 8);
  nn text := nullif(btrim(regexp_replace(coalesce(p_nome,''), '\s+', ' ', 'g')), '');
  em text := nullif(lower(btrim(coalesce(p_email,''))), '');
  an record; bl record; cv record; cl record; mud jsonb := '[]'::jsonb; recusa jsonb := '[]'::jsonb; novo text; pagos int;
  nome_ok boolean;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if p_bid is null then raise exception 'Informe a reserva (p_bid)'; end if;
  if length(d8) < 8 then raise exception 'Telefone do cliente obrigatorio'; end if;
  if nn is null and em is null then raise exception 'Nada para atualizar'; end if;
  if nn is not null and (length(nn) < 2 or length(nn) > 120 or nn !~ '^[[:alpha:]][[:alpha:]''’ .-]*$' or nn ~* 'whatsapp') then raise exception 'Nome invalido'; end if;
  if em is not null and (em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(em) > 200 or em ilike '%@sem-email.lanchaembuzios.com.br') then raise exception 'E-mail do cliente invalido'; end if;
  select * into an from public.anotacoes where bloqueio_id = p_bid for update;
  select * into bl from public.bloqueios where id = p_bid;
  if an.bloqueio_id is null or bl.id is null then raise exception 'Reserva nao encontrada'; end if;
  if right(regexp_replace(coalesce(an.telefone,''), '\D', '', 'g'), 8) <> d8 then raise exception 'O telefone nao e o desta reserva'; end if;
  if an.origem is distinct from 'buzios' then raise exception 'Nao e reserva do site/Lucas'; end if;
  if bl.data < hoje then raise exception 'A data do passeio ja passou'; end if;
  select count(*) into pagos from public.pedidos p where p.bloqueio_id = p_bid and (p.status = 'aprovado' or p.comprovante is not null);
  if coalesce(an.sinal,0) = 0 and an.comprovante is null and pagos = 0 then raise exception 'Reserva sem sinal: use atualizar_cliente_operador'; end if;

  -- nome so troca perfil/vazio ou completa o mesmo primeiro nome
  if nn is not null then
    nome_ok := nullif(btrim(coalesce(an.cliente,'')),'') is null or an.cliente ~* '\(whatsapp\)\s*$'
      or lower(nn) like lower(btrim(regexp_replace(an.cliente, '\s*\(whatsapp\)\s*$', '', 'i'))) || ' %';
    if lower(nn) = lower(btrim(coalesce(an.cliente,''))) then null;
    elsif nome_ok then
      mud := mud || jsonb_build_object('campo','anotacoes.cliente','de',an.cliente,'para',nn);
      if not p_simular then update public.anotacoes set cliente = nn, atualizado_em = now() where bloqueio_id = p_bid; end if;
    else
      recusa := recusa || jsonb_build_object('campo','anotacoes.cliente','atual',an.cliente,'motivo','nome ja gravado e diferente: fica com a equipe');
    end if;
  end if;

  for cv in select * from public.convites c where c.bloqueio_id = p_bid for update loop
    novo := case when nn is not null and lower(nn) <> lower(btrim(coalesce(cv.nome,''))) and (nullif(btrim(coalesce(cv.nome,'')),'') is null or cv.nome ~* '\(whatsapp\)\s*$'
                    or lower(nn) like lower(btrim(regexp_replace(cv.nome, '\s*\(whatsapp\)\s*$', '', 'i'))) || ' %') then nn end;
    if novo is not null then mud := mud || jsonb_build_object('campo','convites.nome','id',cv.id,'de',cv.nome,'para',novo); end if;
    if em is not null and em is distinct from lower(coalesce(cv.email,'')) and (nullif(btrim(coalesce(cv.email,'')),'') is null or cv.email ilike '%@sem-email.lanchaembuzios.com.br') then
      mud := mud || jsonb_build_object('campo','convites.email','id',cv.id,'de',cv.email,'para',em);
      if not p_simular then update public.convites set email = em where id = cv.id; end if;
    elsif em is not null and em is distinct from lower(coalesce(cv.email,'')) then
      recusa := recusa || jsonb_build_object('campo','convites.email','id',cv.id,'atual',cv.email,'motivo','e-mail ja gravado e diferente: fica com a equipe');
    end if;
    if novo is not null and not p_simular then update public.convites set nome = novo where id = cv.id; end if;
  end loop;

  for cl in select c.* from public.clientes c where c.user_id in (select p.cliente from public.pedidos p where p.bloqueio_id = p_bid and p.cliente is not null) for update loop
    novo := case when nn is not null and lower(nn) <> lower(btrim(coalesce(cl.nome,''))) and (nullif(btrim(coalesce(cl.nome,'')),'') is null or cl.nome ~* '\(whatsapp\)\s*$'
                    or lower(nn) like lower(btrim(regexp_replace(cl.nome, '\s*\(whatsapp\)\s*$', '', 'i'))) || ' %') then nn end;
    if novo is not null then
      mud := mud || jsonb_build_object('campo','clientes.nome','de',cl.nome,'para',novo);
      if not p_simular then update public.clientes set nome = novo where user_id = cl.user_id; end if;
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'simulado', p_simular, 'alvo', 'reserva_paga', 'bloqueio_id', p_bid, 'lancha', bl.lancha, 'data', bl.data,
    'mudancas', mud, 'recusas', recusa);
end $function$;
-- Acesso: a ponte da VPS chama com a sessao do OPERADOR (papel authenticated), igual a atualizar_cliente_operador e lancar_reserva_operador;
-- a funcao confere e_admin() ou papel_painel()='operador' por dentro. So service_role quebraria a ponte.
revoke all on function public.atualizar_cliente_pago_operador(bigint, text, text, text, boolean) from public, anon;
grant execute on function public.atualizar_cliente_pago_operador(bigint, text, text, text, boolean) to authenticated, service_role;
