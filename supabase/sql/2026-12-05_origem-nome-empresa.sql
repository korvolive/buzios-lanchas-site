-- publicar: auto
-- Rodrigo 2026-12-05: nos avisos de sinal pago (e-mail, WhatsApp e push) a linha "Quem trouxe" deve dizer o parceiro/vendedor
-- pelo nome que ele conhece, ex.: "parceiro Uai Beach", para acompanhar se os parceiros estão rendendo. Antes vinha o nome da
-- pessoa do perfil (ou o código, quando o perfil não tinha nome). Agora: nome da empresa primeiro (igual ao painel, vendNome),
-- depois o nome da pessoa, depois o código. Só muda o "nome" devolvido; o resto da função é igual (2026-11-13).
CREATE OR REPLACE FUNCTION public.origem_reserva(p_pedido bigint DEFAULT NULL::bigint, p_bloqueio bigint DEFAULT NULL::bigint, p_consulta bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  pd public.pedidos%rowtype; b public.bloqueios%rowtype; c public.consultas%rowtype; vend uuid; quem uuid; v_nome text; do_site boolean := false;
begin
  if p_consulta is not null then
    select * into c from public.consultas where id = p_consulta;
    if c.id is null then return null; end if;
    vend := c.vendedor; quem := c.criado_por;
    if vend is null and quem is null then return jsonb_build_object('tipo', 'site'); end if;
  else
    if p_pedido is not null then select * into pd from public.pedidos where id = p_pedido; end if;
    if pd.id is null and p_bloqueio is not null then select * into pd from public.pedidos where bloqueio_id = p_bloqueio order by id desc limit 1; end if;
    select * into b from public.bloqueios where id = coalesce(p_bloqueio, pd.bloqueio_id);
    if pd.id is null and b.id is null then return null; end if;
    do_site := pd.id is not null and (b.id is null or pd.criado_em < b.criado_em - interval '1 minute');
    vend := coalesce(pd.vendedor, (select vendedor from public.vendas_manuais where bloqueio_id = b.id));
    if pd.oferta is not null then
      select coalesce(o.vendedor, o.criado_por) into quem from public.ofertas o where o.id::text = pd.oferta::text;
    end if;
    if quem is null and not do_site then quem := coalesce(b.trazido_por, b.criado_por); end if;
  end if;
  if vend is not null and exists (select 1 from public.admins where user_id = vend) then quem := vend; vend := null; end if;
  if vend is null and quem is not null and not exists (select 1 from public.admins where user_id = quem)
     and exists (select 1 from public.vendedores where user_id = quem) then vend := quem; end if;
  if vend is not null then
    v_nome := coalesce(nullif(trim((select empresa from public.vendedores where user_id = vend)), ''),
                       nullif(trim((select nome from public.perfis where user_id = vend)), ''),
                       nullif(trim((select nome from public.clientes where user_id = vend)), ''),
                       (select codigo from public.vendedores where user_id = vend));
    return jsonb_build_object('tipo', case when coalesce((select parceiro from public.vendedores where user_id = vend), false) then 'parceiro' else 'vendedor' end, 'nome', v_nome);
  end if;
  if quem is not null and exists (select 1 from public.papeis_painel where user_id = quem and papel = 'operador') then return jsonb_build_object('tipo', 'lucas'); end if;
  if quem is not null and exists (select 1 from public.admins where user_id = quem) then return jsonb_build_object('tipo', 'painel'); end if;
  if quem is not null and exists (select 1 from public.donos where user_id = quem) then
    v_nome := coalesce(nullif(trim((select nome from public.perfis where user_id = quem)), ''), nullif(trim((select nome from public.clientes where user_id = quem)), ''));
    return jsonb_build_object('tipo', 'dono', 'nome', v_nome);
  end if;
  if do_site or (pd.id is not null and quem = pd.cliente) then return jsonb_build_object('tipo', 'site'); end if;
  return null;
end $function$;

revoke all on function public.origem_reserva(bigint, bigint, bigint) from public, anon, authenticated;
grant execute on function public.origem_reserva(bigint, bigint, bigint) to service_role;
