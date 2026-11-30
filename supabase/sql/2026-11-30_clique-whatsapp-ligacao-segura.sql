-- publicar: auto
-- Revisão diária 30/11: o clique no WhatsApp do site só é ligado ao número que chamou quando não há dúvida.
-- 1) site da mesma família da origem (Bordazul = bordazul, cabofriolanchas, lanchasemarraial; a mesma lista de consulta_origem);
-- 2) só liga se houver UM único clique sem dono na janela (10 min antes até 30 s depois); com dois ou mais, não liga nada,
--    para nunca dar a venda de uma pessoa ao clique de outra.
-- Idempotente: refaz as ligações antigas com a regra nova.

create or replace function public._ligar_clique_whatsapp(p_tel text, p_origem text, p_em timestamptz)
returns void language plpgsql security definer set search_path = public as $$
declare t text := public._tel8(p_tel); ids bigint[];
begin
  if t is null then return; end if;
  if exists (select 1 from rastreio_visitas where wa_tel8 = t and criado_em > p_em - interval '30 days') then return; end if;
  select array_agg(v.id) into ids
    from rastreio_visitas v
   where v.evento = 'whatsapp_click' and v.wa_tel8 is null
     and v.criado_em between p_em - interval '10 minutes' and p_em + interval '30 seconds'
     and (coalesce(v.site, '') ~ '(^|\.)(bordazul|cabofriolanchas|lanchasemarraial)\.com\.br') = (p_origem = 'bordazul');
  if coalesce(array_length(ids, 1), 0) <> 1 then return; end if;
  update rastreio_visitas set wa_tel8 = t where id = ids[1];
end $$;
revoke all on function public._ligar_clique_whatsapp(text, text, timestamptz) from public, anon, authenticated;

-- refaz as ligações já feitas com a regra nova
update public.rastreio_visitas set wa_tel8 = null where wa_tel8 is not null;
do $$ declare o record; begin
  for o in select tel, origem, criado_em from public.atendimento_origem order by criado_em loop
    perform public._ligar_clique_whatsapp(o.tel, o.origem, o.criado_em);
  end loop;
end $$;
