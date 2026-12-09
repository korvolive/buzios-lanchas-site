-- publicar: auto
-- Fotógrafo de última hora (Rodrigo 2026-12-09). Até 5 h antes do passeio o cliente contrata direto (fotografo_tarde).
-- Com menos de 5 h (e até 1 h antes) o pedido do fotógrafo vira um "pedido urgente", que NUNCA trava a lancha:
-- * a lancha é pedida e paga normalmente, sem o fotógrafo no valor;
-- * o fotógrafo (ou a empresa) recebe o pedido e aceita ou recusa no painel (até 2 h antes do passeio);
-- * aceitou: a vaga dele fica segurada e o cliente recebe um link de pagamento só do fotógrafo (Pix), com 30 min para pagar;
-- * pagou: o fotógrafo entra na reserva como se tivesse sido contratado junto (mesma regra de repasse depois do passeio);
-- * recusou, não respondeu ou não pagou: o cliente é avisado e nada é cobrado.
-- Idempotente.

-- o site manda o fotógrafo pedido e a escolha de uso das fotos junto com a lancha
alter table public.pedidos add column if not exists foto_urgente uuid references public.fotografos(id);
alter table public.pedidos add column if not exists foto_urgente_uso boolean;

create table if not exists public.foto_urgentes (
  id bigint generated always as identity primary key,
  pedido bigint not null references public.pedidos(id) on delete cascade,
  fotografo uuid not null references public.fotografos(id),
  foto_uso boolean not null,
  status text not null default 'pedido' check (status in ('pedido', 'aceito', 'recusado', 'expirado', 'pago', 'cancelado')),
  neto numeric, valor numeric,
  criado_em timestamptz not null default now(),
  responder_ate timestamptz not null,
  respondido_em timestamptz,
  pagar_ate timestamptz,
  hold_id bigint,                         -- linha em fotografo_dias que segura a vaga depois do aceite
  asaas_id text, pix_payload text, pix_img text, invoice_url text,
  pago_em timestamptz,
  avisado text not null default ''        -- avisos já mandados: f (fotógrafo), a (cliente aceito), r (cliente recusado/expirado), p (pago)
);
alter table public.foto_urgentes enable row level security;
create unique index if not exists foto_urgentes_um_vivo on public.foto_urgentes (pedido) where status in ('pedido', 'aceito', 'pago');
create index if not exists foto_urgentes_fotografo on public.foto_urgentes (fotografo, status);
revoke all on public.foto_urgentes from anon, authenticated;

-- início do passeio (Brasília)
create or replace function public.passeio_inicio(d date, horario text, hora_ini text)
returns timestamptz language sql stable set search_path to 'public' as $$
  select (d + coalesce(case when hora_ini ~ '^\d{1,2}:\d{2}' then hora_ini::time end,
           case horario when 'tarde' then time '14:00' when 'noite' then time '18:00' else time '10:00' end)) at time zone 'America/Sao_Paulo'
$$;

-- cliente não troca depois do pedido (só o servidor)
create or replace function public.tg_pedido_foto_urgente_trava()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  if tg_op = 'UPDATE' and auth.uid() is not null and not public.e_admin() then
    new.foto_urgente := old.foto_urgente; new.foto_urgente_uso := old.foto_urgente_uso;
  end if;
  return new;
end $$;
drop trigger if exists pedido_foto_urgente_trava on public.pedidos;
create trigger pedido_foto_urgente_trava before update on public.pedidos for each row execute function public.tg_pedido_foto_urgente_trava();

-- pedido novo com fotógrafo de última hora: registra o pedido urgente. Qualquer problema só ignora (a lancha nunca é recusada por isso)
create or replace function public.tg_pedido_foto_urgente()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare f public.fotografos; ini timestamptz; cap int;
begin
  if new.foto_urgente is null or new.fotografo is not null then return null; end if;
  begin
    select * into f from public.fotografos where id = new.foto_urgente;
    if f.id is null or not f.ativo or f.oculto or f.diaria is null or f.user_id = new.cliente then return null; end if;
    ini := public.passeio_inicio(new.data, new.horario, new.hora_ini::text);
    if now() > ini - interval '1 hour' then return null; end if;
    cap := public.lancha_capacidade(new.lancha);
    if cap is not null and coalesce(new.pessoas, 0) + 1 > cap then return null; end if;
    if public.fotografo_livre(f.id, new.data) is null then return null; end if;
    insert into public.foto_urgentes (pedido, fotografo, foto_uso, neto, valor, responder_ate)
    values (new.id, f.id, coalesce(new.foto_urgente_uso, false), f.diaria,
            case when new.foto_urgente_uso then public.fotografo_valor(f.diaria, 15) else public.fotografo_valor_x(f.diaria, 30) end,
            least(ini - interval '2 hours', now() + interval '2 hours'))
    on conflict do nothing;
  exception when others then
    raise warning 'foto_urgente pedido %: %', new.id, sqlerrm;
  end;
  return null;
end $$;
revoke all on function public.tg_pedido_foto_urgente() from public, anon, authenticated;
drop trigger if exists pedido_foto_urgente on public.pedidos;
create trigger pedido_foto_urgente after insert on public.pedidos for each row execute function public.tg_pedido_foto_urgente();

-- fotógrafo (ou administrador) vê os pedidos urgentes dele
create or replace function public.foto_urgentes_meus(p_fotografo uuid default null)
returns table (id bigint, pedido bigint, status text, lancha text, data date, horario text, hora_ini text, hora_fim text, embarque text,
               pessoas int, foto_uso boolean, neto numeric, responder_ate timestamptz, pagar_ate timestamptz, pago boolean, criado_em timestamptz)
language plpgsql stable security definer set search_path to 'public' as $$
declare f uuid := p_fotografo;
begin
  if f is null then select x.id into f from public.fotografos x where x.user_id = auth.uid(); end if;
  if f is null or not public.pode_fotografo(f) then return; end if;
  return query
  select u.id, u.pedido, u.status, l.nome, p.data, p.horario, coalesce(an.hora_ini, p.hora_ini), coalesce(an.hora_fim, p.hora_fim),
         coalesce(an.embarque, p.embarque), coalesce(an.pessoas, p.pessoas), u.foto_uso, u.neto, u.responder_ate, u.pagar_ate,
         u.pago_em is not null, u.criado_em
    from public.foto_urgentes u join public.pedidos p on p.id = u.pedido
    left join public.lanchas l on l.slug = p.lancha
    left join public.anotacoes an on an.bloqueio_id = p.bloqueio_id
   where u.fotografo = f and p.data >= (now() at time zone 'America/Sao_Paulo')::date and u.status in ('pedido', 'aceito')
   order by u.criado_em desc;
end $$;
revoke all on function public.foto_urgentes_meus(uuid) from public, anon;
grant execute on function public.foto_urgentes_meus(uuid) to authenticated;

-- aceitar/recusar. Aceitar segura a vaga (linha em fotografo_dias sem pedido) e abre 30 min para o cliente pagar
create or replace function public.foto_urgente_responder(p_id bigint, p_aceitar boolean)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare u public.foto_urgentes; p public.pedidos; vg int; h bigint; ini timestamptz;
begin
  select * into u from public.foto_urgentes where id = p_id for update;
  if u.id is null or not public.pode_fotografo(u.fotografo) then raise exception 'SEM_PERMISSAO'; end if;
  if u.status <> 'pedido' then return jsonb_build_object('erro', 'respondido', 'status', u.status); end if;
  select * into p from public.pedidos where id = u.pedido;
  ini := public.passeio_inicio(p.data, p.horario, p.hora_ini::text);
  if now() > u.responder_ate or p.status in ('cancelado', 'recusado') then
    update public.foto_urgentes set status = 'expirado', respondido_em = now() where id = u.id;
    return jsonb_build_object('erro', 'expirado');
  end if;
  if not p_aceitar then
    update public.foto_urgentes set status = 'recusado', respondido_em = now() where id = u.id;
    return jsonb_build_object('ok', true, 'status', 'recusado');
  end if;
  vg := public.fotografo_livre(u.fotografo, p.data);
  if vg is null then
    update public.foto_urgentes set status = 'expirado', respondido_em = now() where id = u.id;
    return jsonb_build_object('erro', 'ocupado');
  end if;
  insert into public.fotografo_dias (fotografo, data, tipo, obs, vaga) values (u.fotografo, p.data, 'passeio', 'urgente:' || u.id, vg) returning id into h;
  update public.foto_urgentes set status = 'aceito', respondido_em = now(), hold_id = h,
         pagar_ate = least(now() + interval '30 minutes', ini - interval '1 hour') where id = u.id;
  return jsonb_build_object('ok', true, 'status', 'aceito');
exception when unique_violation then
  return jsonb_build_object('erro', 'ocupado');
end $$;
revoke all on function public.foto_urgente_responder(bigint, boolean) from public, anon;
grant execute on function public.foto_urgente_responder(bigint, boolean) to authenticated;

-- pagou (servidor, depois de conferir no Asaas): solta a vaga segurada e põe o fotógrafo na reserva com o valor combinado
create or replace function public.foto_urgente_pago(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare u public.foto_urgentes; p public.pedidos;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select * into u from public.foto_urgentes where id = p_id for update;
  if u.id is null then return jsonb_build_object('erro', 'urgente'); end if;
  if u.status = 'pago' then return jsonb_build_object('ok', true, 'ja', true); end if;
  update public.foto_urgentes set status = 'pago', pago_em = coalesce(pago_em, now()) where id = u.id;
  select * into p from public.pedidos where id = u.pedido;
  if p.fotografo is not null then return jsonb_build_object('ok', true, 'aviso', 'ja_tinha'); end if;
  if u.hold_id is not null then update public.fotografo_dias set removido_em = now() where id = u.hold_id and removido_em is null; end if;
  perform set_config('app.foto_urgente', '1', true);
  begin
    update public.pedidos set fotografo = u.fotografo, foto_uso = u.foto_uso, atualizado_em = now() where id = u.pedido;
  exception when others then
    raise warning 'foto_urgente_pago %: %', u.id, sqlerrm;
    return jsonb_build_object('ok', true, 'aviso', 'conferir', 'erro_banco', left(sqlerrm, 120));
  end;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.foto_urgente_pago(bigint) from public, anon, authenticated;
grant execute on function public.foto_urgente_pago(bigint) to service_role;

-- robô: vence quem não respondeu a tempo e quem não pagou; solta a vaga segurada
create or replace function public.foto_urgentes_vencer()
returns int language plpgsql security definer set search_path to 'public' as $$
declare n int := 0; r record;
begin
  for r in select * from public.foto_urgentes where (status = 'pedido' and now() > responder_ate) or (status = 'aceito' and pago_em is null and now() > pagar_ate) for update skip locked loop
    if r.hold_id is not null then update public.fotografo_dias set removido_em = now() where id = r.hold_id and removido_em is null; end if;
    update public.foto_urgentes set status = 'expirado', respondido_em = coalesce(respondido_em, now()) where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.foto_urgentes_vencer() from public, anon, authenticated;
grant execute on function public.foto_urgentes_vencer() to service_role;

-- valor do fotógrafo ao entrar depois de pago: igual ao combinado no pedido urgente; o limite de 5 h não vale para este caso
do $$
declare d text;
begin
  d := pg_get_functiondef('public.tg_pedido_fotografo()'::regprocedure);
  if position('app.foto_urgente' in d) = 0 then
    d := replace(d, 'if not public.e_admin() and public.fotografo_tarde(', 'if not public.e_admin() and coalesce(current_setting(''app.foto_urgente'', true), '''') <> ''1'' and public.fotografo_tarde(');
    if position('app.foto_urgente' in d) = 0 then raise exception 'fotografo_urgente: trecho do limite de 5 h não achado'; end if;
    execute d;
  end if;
end $$;
