-- publicar: auto
-- Código de referência do vendedor no WhatsApp ("(ref. JOEL716)") voltou a ser gravado (24/12/2026).
-- Desde a recriação de 11/12 a função só aceitava admin ou service_role; a ponte do WhatsApp entra como operador
-- e recebia "Sem acesso" em silêncio: nenhum cliente que chegou pelo código de um vendedor ficou ligado a ele desde 12/12.
-- Volta a aceitar o operador (como lancar_reserva_operador, preco_vendedor e registrar_cotacao). Resto igual.
-- Mesma assinatura: create or replace mantém as permissões.
create or replace function public.registrar_ref_vendedor(p_tel text, p_cod text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v public.vendedores%rowtype; dig text := right(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'), 10);
        f text := regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'); cc text;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or coalesce(auth.role(), '') = 'service_role') then
    raise exception 'Sem acesso'; end if;
  if length(dig) < 8 then return jsonb_build_object('ok', false); end if;
  select * into v from public.vendedores where user_id = public._vendedor_por_codigo(p_cod) and ativo;
  if v.user_id is null then return jsonb_build_object('ok', false); end if;
  insert into public.ref_vendedor_tel (tel, vendedor) values (dig, v.user_id)
    on conflict (tel) do update set vendedor = excluded.vendedor, criado_em = now();
  -- (2026-12-11) a mensagem veio do próprio WhatsApp do cliente: vale como lead confirmado (como o código do link)
  if (length(f) = 10 or length(f) = 11) and left(f, 2) <> '55' then f := '55' || f; end if;
  if length(f) between 12 and 16
     and not exists (select 1 from (select user_id, whatsapp t from public.clientes union all select user_id, telefone from public.perfis
                                    union all select user_id, telefone from public.marinheiros union all select user_id, telefone from public.freelancers) x
                      where length(public._dig(x.t)) >= 10 and right(public._dig(x.t), 10) = dig and public.e_equipe(x.user_id)) then
    cc := case when left(f, 2) = '55' then '55' else coalesce((select c from unnest(array['34','51','52','53','54','56','57','58','502','503','504','505','506','507','591','593','595','598']) c where left(f, length(c)) = c limit 1), '') end;
    begin
      insert into public.vendedor_leads (vendedor, nome, telefone, lang, origem, wa_ok_em)
        values (v.user_id, 'Cliente do WhatsApp', f, case when cc = '55' then 'pt' when cc <> '' then 'es' else 'en' end, 'ref', now())
        on conflict (telefone) do update set wa_ok_em = coalesce(vendedor_leads.wa_ok_em, now())
          where vendedor_leads.vendedor = excluded.vendedor and vendedor_leads.concluido_em is null;
    exception when others then null;  -- nunca impede o registro da ref
    end;
  end if;
  return jsonb_build_object('ok', true, 'codigo', v.codigo, 'parceiro', coalesce(v.parceiro, false));
end $function$;
