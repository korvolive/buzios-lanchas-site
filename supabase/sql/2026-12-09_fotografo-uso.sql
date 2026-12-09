-- publicar: auto
-- Fotógrafo (Rodrigo 2026-12-09): uso das fotos pela Búzios Lanchas. Ao contratar, o cliente escolhe (nada vem marcado):
--   "Pode usar nas redes da Búzios Lanchas" = comissão normal do fotógrafo (padrão 15%), ou
--   "Só para mim (exclusivo)" = comissão + 15 pontos (padrão 30%).
-- O fotógrafo recebe a mesma diária nos dois casos. A escolha fica gravada no pedido com data e hora (foto_uso, foto_uso_em)
-- e o fotógrafo vê na agenda se pode repassar as fotos. Idempotente.
alter table public.pedidos add column if not exists foto_uso boolean;
alter table public.pedidos add column if not exists foto_uso_em timestamptz;

-- preço exclusivo: comissão do fotógrafo + 15 pontos, arredondado de 10 em 10 como o normal
create or replace function public.fotografo_valor_x(diaria numeric, pct int)
returns numeric language sql immutable set search_path to 'public' as $$
  select case when diaria is null or diaria <= 0 then null
    else diaria + round(diaria * (greatest(least(coalesce(pct, 15), 20), 5) + 15) / 100.0 / 10) * 10 end
$$;

-- roda depois de pedido_fotografo (ordem alfabética), que põe neto, comissão e valor normais
create or replace function public.tg_pedido_foto_uso()
returns trigger language plpgsql set search_path to 'public' as $$
declare base int;
begin
  if new.fotografo is null then new.foto_uso := null; new.foto_uso_em := null; return new; end if;
  if tg_op = 'UPDATE' and old.status is distinct from 'pendente' and new.fotografo is not distinct from old.fotografo then
    new.foto_uso := old.foto_uso; new.foto_uso_em := old.foto_uso_em; new.fotografo_pct := old.fotografo_pct; new.fotografo_valor := old.fotografo_valor; return new;
  end if;
  -- o site manda a escolha junto com o fotógrafo; sem ela, o banco recusa (pedido feito pelo cliente)
  if tg_op = 'INSERT' and new.foto_uso is null and auth.uid() is not null and not public.e_admin() then raise exception 'FOTOGRAFO_USO'; end if;
  -- comissão base: recém-calculada por pedido_fotografo (fotógrafo novo) ou a combinada antes (só mudou a escolha)
  if tg_op = 'INSERT' or new.fotografo is distinct from old.fotografo then base := new.fotografo_pct;
  else base := case when old.foto_uso is false then old.fotografo_pct - 15 else old.fotografo_pct end; end if;
  if new.foto_uso is false then
    new.fotografo_pct := base + 15; new.fotografo_valor := public.fotografo_valor_x(new.fotografo_neto, base);
  else
    new.fotografo_pct := base; new.fotografo_valor := public.fotografo_valor(new.fotografo_neto, base);
  end if;
  if tg_op = 'INSERT' or new.foto_uso is distinct from old.foto_uso then new.foto_uso_em := case when new.foto_uso is null then null else now() end; end if;
  return new;
end $$;
revoke all on function public.tg_pedido_foto_uso() from public, anon, authenticated;
drop trigger if exists pedido_foto_uso on public.pedidos;
drop trigger if exists pedido_fotografo_uso on public.pedidos;
create trigger pedido_fotografo_uso before insert or update on public.pedidos
  for each row execute function public.tg_pedido_foto_uso();

drop function if exists public.fotografo_pedido(bigint, uuid);
create or replace function public.fotografo_pedido(pid bigint, p_fotografo uuid, p_uso boolean default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; f public.fotografos;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select * into p from public.pedidos where id = pid for update;
  if p.id is null then return jsonb_build_object('erro', 'pedido'); end if;
  if p.status <> 'pendente' then return jsonb_build_object('erro', 'status'); end if;
  if p.comprovante_em is not null
     or exists (select 1 from public.pagamentos_pp x where x.pedido = pid and (x.pago_em is not null or x.captura is not null or x.order_id is not null))
     or exists (select 1 from public.pagamentos_asaas a where a.pedido = pid and a.pago_em is not null) then return jsonb_build_object('erro', 'pago'); end if;
  if exists (select 1 from public.anotacoes a where a.bloqueio_id = p.bloqueio_id and a.grupo is not null) then return jsonb_build_object('erro', 'grupo'); end if;
  if p_fotografo is not null then
    select * into f from public.fotografos where id = p_fotografo;
    if f.id is null or not f.ativo or f.oculto or f.diaria is null then return jsonb_build_object('erro', 'indisponivel'); end if;
  end if;
  -- autorização de uso das fotos: Sim ou Não obrigatório ao pôr o fotógrafo (Rodrigo 2026-12-09)
  if p_fotografo is not null and p_uso is null and p.foto_uso is null then return jsonb_build_object('erro', 'uso'); end if;
  if p.fotografo is not distinct from p_fotografo then
    if p_uso is not null and p_fotografo is not null then update public.pedidos set foto_uso = p_uso where id = pid; end if;
    return jsonb_build_object('ok', true, 'valor', p.fotografo_valor);
  end if;
  begin
    update public.pedidos set fotografo = p_fotografo, foto_uso = case when p_fotografo is null then null else coalesce(p_uso, p.foto_uso) end, atualizado_em = now() where id = pid returning * into p;
  exception when raise_exception then
    return jsonb_build_object('erro', case when sqlerrm like 'FOTOGRAFO_LOTACAO%' then 'lotacao' when sqlerrm like 'FOTOGRAFO_OCUPADO%' then 'ocupado' else 'indisponivel' end);
  end;
  return jsonb_build_object('ok', true, 'valor', p.fotografo_valor);
end $$;
revoke all on function public.fotografo_pedido(bigint, uuid, boolean) from public, anon, authenticated;
grant execute on function public.fotografo_pedido(bigint, uuid, boolean) to service_role;

drop function if exists public.fotografo_agenda(uuid);
create or replace function public.fotografo_agenda(p_fotografo uuid default null)
returns table (data date, tipo text, obs text, pedido bigint, lancha text, horario text, hora_ini text, hora_fim text, embarque text,
               pessoas int, pago boolean, cliente text, whatsapp text, valor numeric, repasse text, foto_uso boolean)
language plpgsql stable security definer set search_path to 'public' as $$
declare f uuid := p_fotografo;
begin
  if f is null then select id into f from public.fotografos where user_id = auth.uid(); end if;
  if f is null or not public.pode_fotografo(f) then return; end if;
  return query
  select d.data, d.tipo, d.obs, p.id, l.nome, p.horario,
         coalesce(an.hora_ini, p.hora_ini), coalesce(an.hora_fim, p.hora_fim), coalesce(an.embarque, p.embarque),
         coalesce(an.pessoas, p.pessoas), p.status = 'aprovado',
         case when p.status = 'aprovado' then coalesce(nullif(btrim(an.cliente), ''), c.nome) end,
         case when p.status = 'aprovado' then coalesce(nullif(btrim(an.telefone), ''), c.whatsapp) end,
         p.fotografo_neto, p.fotografo_repasse, p.foto_uso
    from public.fotografo_dias d
    left join public.pedidos p on p.id = d.pedido_id
    left join public.lanchas l on l.slug = p.lancha
    left join public.anotacoes an on an.bloqueio_id = p.bloqueio_id
    left join public.clientes c on c.user_id = p.cliente
   where d.fotografo = f and d.removido_em is null and d.data >= (now() at time zone 'America/Sao_Paulo')::date - 60
   order by d.data;
end $$;
revoke all on function public.fotografo_agenda(uuid) from public, anon;
grant execute on function public.fotografo_agenda(uuid) to authenticated;

-- site: preço normal (com uso) e exclusivo
create or replace function public.fotografos_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'nome', f.nome, 'foto', f.foto, 'fotos', f.fotos, 'videos', f.videos, 'bio', f.bio, 'qtd_fotos', f.qtd_fotos, 'qtd_videos', f.qtd_videos, 'drone', f.drone, 'prazo', f.prazo, 'obs', f.obs,
      'valor', public.fotografo_valor(f.diaria, f.comissao_pct),
      'valor_x', public.fotografo_valor_x(f.diaria, f.comissao_pct),
      'livre', p_data is null or not exists (select 1 from public.fotografo_dias d where d.fotografo = f.id and d.data = p_data and d.removido_em is null))
    order by public.fotografo_valor(f.diaria, f.comissao_pct), f.nome), '[]'::jsonb)
  from public.fotografos f
  where f.ativo and not f.oculto and f.diaria is not null and f.foto is not null
    and jsonb_array_length(f.fotos) + jsonb_array_length(f.videos) >= 2
    and f.prazo is not null and coalesce(f.qtd_fotos, 0) + coalesce(f.qtd_videos, 0) >= 1
$$;
