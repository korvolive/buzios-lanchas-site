-- publicar: auto
-- Rodrigo 18/12: o pedido do mercado chega no WhatsApp do dono (Thiago, número da conta) E no WhatsApp da entrega (delivery do Duo).
-- Coluna nova mercados.whatsapp_entrega (o mercado edita no perfil). Começa com o número da loja (22) 99733-1052. Idempotente.
alter table public.mercados add column if not exists whatsapp_entrega text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'mercados_whatsapp_entrega_len') then
    alter table public.mercados add constraint mercados_whatsapp_entrega_len check (whatsapp_entrega is null or char_length(whatsapp_entrega) <= 30);
  end if;
end $$;
update public.mercados set whatsapp_entrega = '5522997331052'
 where nome = 'Duo Market' and whatsapp_entrega is null;

create or replace function public.mercado_salvar(p jsonb)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v public.mercados; adm boolean := public.e_admin(); n int; d numeric;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if v_id is null then v_id := public._mercado_meu(); end if;
  if v_id is null or not public.pode_mercado(v_id) then raise exception 'SEM_PERMISSAO'; end if;
  select * into v from public.mercados where id = v_id for update;
  if p ? 'nome' then v.nome := left(coalesce(nullif(btrim(p->>'nome'), ''), v.nome), 60); end if;
  if p ? 'bio' then v.bio := nullif(left(btrim(coalesce(p->>'bio', '')), 500), ''); end if;
  if p ? 'whatsapp' then v.whatsapp := nullif(left(btrim(coalesce(p->>'whatsapp', '')), 30), ''); end if;
  if p ? 'whatsapp_entrega' then v.whatsapp_entrega := nullif(left(btrim(coalesce(p->>'whatsapp_entrega', '')), 30), ''); end if;
  if p ? 'instagram' then
    v.instagram := nullif(regexp_replace(btrim(coalesce(p->>'instagram', '')), '^@|^https?://(www\.)?instagram\.com/|/$', '', 'g'), '');
    if v.instagram is not null and v.instagram !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'INSTAGRAM'; end if;
  end if;
  if p ? 'foto' then
    v.foto := nullif(p->>'foto', '');
    if v.foto is not null and v.foto !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/mercado-' || v_id::text || '/[A-Za-z0-9._-]+$')
       and v.foto !~ '^https://www\.lanchaembuzios\.com\.br/img/parceiros/[a-z0-9_-]+\.png$' then raise exception 'FOTOS'; end if;
  end if;
  if adm and p ? 'comissao_pct' then
    n := nullif(p->>'comissao_pct', '')::int;
    if n is null or n < 0 or n > 40 then raise exception 'COMISSAO'; end if;
    v.comissao_pct := n;
  end if;
  if adm and p ? 'minimo' then
    d := nullif(p->>'minimo', '')::numeric;
    if d is null or d < 0 or d > 5000 then raise exception 'MINIMO'; end if;
    v.minimo := round(d);
  end if;
  if adm and p ? 'antecedencia_h' then
    n := nullif(p->>'antecedencia_h', '')::int;
    if n is null or n < 1 or n > 72 then raise exception 'ANTECEDENCIA'; end if;
    v.antecedencia_h := n;
  end if;
  if adm and p ? 'oculto' then v.oculto := coalesce((p->>'oculto')::boolean, true); end if;
  if adm and p ? 'ativo' then v.ativo := coalesce((p->>'ativo')::boolean, true); end if;
  if not v.oculto and v.foto is null then raise exception 'SEM_FOTO'; end if;
  if not v.oculto and v.whatsapp is null then raise exception 'SEM_WHATSAPP'; end if;
  update public.mercados set nome = v.nome, bio = v.bio, whatsapp = v.whatsapp, whatsapp_entrega = v.whatsapp_entrega, instagram = v.instagram, foto = v.foto,
    comissao_pct = v.comissao_pct, minimo = v.minimo, antecedencia_h = v.antecedencia_h, oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
   where id = v_id;
  return v_id;
end $$;
revoke all on function public.mercado_salvar(jsonb) from public, anon;
grant execute on function public.mercado_salvar(jsonb) to authenticated;
