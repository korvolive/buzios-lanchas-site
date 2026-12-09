-- publicar: auto
-- Empresa de fotografia (Rodrigo 2026-12-09): um perfil de fotógrafo marcado como empresa (CNPJ no Asaas) com vários fotógrafos.
-- * No site aparece como um card só, com o nome da empresa. O cliente fica sabendo só da empresa (não de qual fotógrafo vai).
-- * A empresa diz quantas lanchas atende por dia (vagas, 1 a 20). O site vende até esse número no mesmo dia e para quando lota.
-- * Fechar um dia na agenda fecha a empresa inteira nesse dia.
-- * O cliente paga direto (sem aprovação da empresa). A empresa recebe o aviso do passeio e manda quem estiver livre.
-- * Fotógrafo avulso continua igual: 1 lancha por dia.
-- Idempotente.

alter table public.fotografos add column if not exists empresa boolean not null default false;
alter table public.fotografos add column if not exists vagas int not null default 1;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'fotografos_vagas_check') then
    alter table public.fotografos add constraint fotografos_vagas_check check (vagas between 1 and 20);
  end if;
end $$;

-- cada passeio ocupa uma vaga do dia; avulso tem só a vaga 1 (igual a antes: um por dia). Bloqueio de empresa usa a vaga 0.
alter table public.fotografo_dias add column if not exists vaga int not null default 1;
create unique index if not exists fotografo_dias_vaga on public.fotografo_dias (fotografo, data, vaga) where removido_em is null;
drop index if exists public.fotografo_dias_um_por_dia;

-- primeira vaga livre do fotógrafo na data (null = ocupado ou dia fechado). excl = pedido que já está nessa vaga (não conta)
create or replace function public.fotografo_livre(f uuid, d date, excl bigint default null)
returns int language sql stable security definer set search_path to 'public' as $$
  select case
    when x.id is null or d is null then null
    when exists (select 1 from public.fotografo_dias b where b.fotografo = f and b.data = d and b.removido_em is null and b.tipo = 'bloqueio') then null
    else (select min(n)::int from generate_series(1, case when x.empresa then x.vagas else 1 end) n
           where not exists (select 1 from public.fotografo_dias p where p.fotografo = f and p.data = d and p.removido_em is null
                               and p.tipo = 'passeio' and p.vaga = n and p.pedido_id is distinct from excl))
  end
  from (select (select id from public.fotografos where id = f) id,
               (select empresa from public.fotografos where id = f) empresa,
               (select vagas from public.fotografos where id = f) vagas) x
$$;
revoke all on function public.fotografo_livre(uuid, date, bigint) from public, anon, authenticated;

-- antecedência mínima (Rodrigo 2026-12-09): fotógrafo só até 5 horas antes do início do passeio (horário de Brasília)
create or replace function public.fotografo_tarde(d date, horario text, hora_ini text)
returns boolean language sql stable set search_path to 'public' as $$
  select d is null or now() > ((d + coalesce(case when hora_ini ~ '^\d{1,2}:\d{2}' then hora_ini::time end,
           case horario when 'tarde' then time '14:00' when 'noite' then time '18:00' else time '10:00' end)) at time zone 'America/Sao_Paulo') - interval '5 hours'
$$;
grant execute on function public.fotografo_tarde(date, text, text) to anon, authenticated;

-- troca um trecho de uma função existente (mesmo método do arquivo do fotógrafo)
create or replace function public._fotografo_troca(fn text, de text, para text)
returns void language plpgsql set search_path to 'public' as $$
declare d text;
begin
  d := pg_get_functiondef(fn::regprocedure);
  if position(para in d) > 0 then return; end if;
  if position(de in d) = 0 then raise exception 'fotografo: trecho não achado em %: %', fn, left(de, 80); end if;
  execute replace(d, de, para);
end $$;
do $$ begin
  -- pedido com fotógrafo: confere a vaga (empresa: até N no mesmo dia)
  perform public._fotografo_troca('public.tg_pedido_fotografo()',
    'if exists (select 1 from public.fotografo_dias d where d.fotografo = new.fotografo and d.data = new.data and d.removido_em is null
               and d.pedido_id is distinct from new.id) then raise exception ''FOTOGRAFO_OCUPADO''; end if;',
    'if public.fotografo_livre(new.fotografo, new.data, new.id) is null then raise exception ''FOTOGRAFO_OCUPADO''; end if;');
  -- antecedência: fotógrafo novo no pedido só até 5 h antes (o administrador pode)
  perform public._fotografo_troca('public.tg_pedido_fotografo()',
    '  -- o fotógrafo ocupa um lugar: com fotógrafo, até capacidade - 1 pessoas',
    '  if not public.e_admin() and public.fotografo_tarde(new.data, new.horario, new.hora_ini::text) then raise exception ''FOTOGRAFO_TARDE''; end if;
  -- o fotógrafo ocupa um lugar: com fotógrafo, até capacidade - 1 pessoas');
  perform public._fotografo_troca('public.fotografo_pedido(bigint,uuid,boolean)',
    'when sqlerrm like ''FOTOGRAFO_OCUPADO%'' then ''ocupado''',
    'when sqlerrm like ''FOTOGRAFO_OCUPADO%'' then ''ocupado'' when sqlerrm like ''FOTOGRAFO_TARDE%'' then ''tarde''');
  -- vaga na hora de pagar (prazo vencido)
  perform public._fotografo_troca('public.pp_vaga(bigint,boolean)',
    'or exists (select 1 from fotografo_dias d where d.fotografo = p.fotografo and d.data = p.data and d.removido_em is null)) then',
    'or public.fotografo_livre(p.fotografo, p.data, pid) is null) then');
end $$;
drop function if exists public._fotografo_troca(text, text, text);

-- o dia (a vaga) do fotógrafo fica preso enquanto o pedido está vivo (pendente no prazo ou pago) e solta quando ele cai
create or replace function public.tg_pedido_fotografo_dia()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare vivo boolean := new.fotografo is not null and coalesce(new.motivo, '') <> 'credito'
    and (new.status = 'aprovado' or (new.status = 'pendente' and (new.prazo_vencido_em is null or new.comprovante_em is not null)));
  u public.fotografo_dias; vg int;
begin
  select * into u from public.fotografo_dias where pedido_id = new.id and removido_em is null limit 1;
  if not vivo then
    if u.id is not null then update public.fotografo_dias set removido_em = now() where id = u.id; end if;
    return null;
  end if;
  if u.id is null then
    vg := public.fotografo_livre(new.fotografo, new.data, new.id);
    begin
      if vg is null then raise unique_violation; end if;
      insert into public.fotografo_dias (fotografo, data, tipo, pedido_id, criado_por, vaga) values (new.fotografo, new.data, 'passeio', new.id, new.cliente, vg);
    exception when unique_violation then
      -- pagamento confirmando: nunca derruba (avisa o cliente no chat; o administrador resolve)
      if tg_op = 'UPDATE' and new.status = 'aprovado' then
        raise warning 'FOTOGRAFO_CONFLITO pedido % pago mas o fotógrafo ficou ocupado', new.id;
        perform public.fotografo_avisa_conflito(new.id);
      else
        raise exception 'FOTOGRAFO_OCUPADO';
      end if;
    end;
  elsif (u.fotografo, u.data) is distinct from (new.fotografo, new.data) then
    vg := public.fotografo_livre(new.fotografo, new.data, new.id);
    begin
      if vg is null then raise unique_violation; end if;
      update public.fotografo_dias set fotografo = new.fotografo, data = new.data, vaga = vg where id = u.id;
    exception when unique_violation then raise exception 'FOTOGRAFO_OCUPADO';
    end;
  end if;
  return null;
end $$;

-- calendário: fechar/abrir um dia. Avulso: dia com passeio não muda. Empresa: fecha o que sobrou do dia (os passeios marcados continuam)
create or replace function public.fotografo_bloquear(p_data date, p_bloquear boolean, p_obs text default null, p_fotografo uuid default null)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare f uuid := p_fotografo; emp boolean; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if f is null then select id into f from public.fotografos where user_id = auth.uid(); end if;
  if f is null or not public.pode_fotografo(f) then raise exception 'SEM_PERMISSAO'; end if;
  if p_data is null or p_data < hoje or p_data > hoje + interval '2 years' then raise exception 'DATA'; end if;
  select empresa into emp from public.fotografos where id = f;
  if p_bloquear then
    if exists (select 1 from public.fotografo_dias where fotografo = f and data = p_data and removido_em is null
                 and (tipo = 'bloqueio' or not emp)) then return true; end if;
    insert into public.fotografo_dias (fotografo, data, tipo, obs, vaga) values (f, p_data, 'bloqueio', nullif(left(btrim(coalesce(p_obs, '')), 120), ''), case when emp then 0 else 1 end);
  else
    if not emp and exists (select 1 from public.fotografo_dias where fotografo = f and data = p_data and removido_em is null and tipo = 'passeio') then raise exception 'TEM_PASSEIO'; end if;
    update public.fotografo_dias set removido_em = now() where fotografo = f and data = p_data and removido_em is null and tipo = 'bloqueio';
  end if;
  return true;
end $$;
revoke all on function public.fotografo_bloquear(date, boolean, text, uuid) from public, anon;
grant execute on function public.fotografo_bloquear(date, boolean, text, uuid) to authenticated;

-- administrador marca/desmarca empresa; a empresa (ou o administrador) diz quantas lanchas atende por dia
create or replace function public.fotografo_empresa(p_id uuid, p_empresa boolean default null, p_vagas int default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare f public.fotografos;
begin
  select * into f from public.fotografos where id = p_id;
  if f.id is null or not public.pode_fotografo(f.id) then raise exception 'SEM_PERMISSAO'; end if;
  if p_empresa is not null then
    if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
    update public.fotografos set empresa = p_empresa, vagas = case when p_empresa then greatest(vagas, 1) else 1 end, atualizado_em = now() where id = p_id;
  end if;
  if p_vagas is not null then
    if p_vagas < 1 or p_vagas > 20 then raise exception 'VAGAS'; end if;
    update public.fotografos set vagas = p_vagas, atualizado_em = now() where id = p_id and empresa;
  end if;
  select * into f from public.fotografos where id = p_id;
  return jsonb_build_object('empresa', f.empresa, 'vagas', f.vagas);
end $$;
revoke all on function public.fotografo_empresa(uuid, boolean, int) from public, anon;
grant execute on function public.fotografo_empresa(uuid, boolean, int) to authenticated;

drop function if exists public.fotografos_admin();
create or replace function public.fotografos_admin()
returns table (id uuid, user_id uuid, nome text, foto text, diaria numeric, comissao_pct int, valor numeric, ativo boolean, oculto boolean,
               conta_ok boolean, proximos int, email text, empresa boolean, vagas int)
language sql stable security definer set search_path to 'public', 'auth' as $$
  select f.id, f.user_id, f.nome, f.foto, f.diaria, f.comissao_pct, public.fotografo_valor(f.diaria, 15), f.ativo, f.oculto,
         exists (select 1 from public.asaas_contas c where c.user_id = f.user_id and c.aprovada_em is not null),
         (select count(*)::int from public.fotografo_dias d where d.fotografo = f.id and d.tipo = 'passeio' and d.removido_em is null
            and d.data >= (now() at time zone 'America/Sao_Paulo')::date),
         (select x.email::text from auth.users x where x.id = f.user_id), f.empresa, f.vagas
  from public.fotografos f where public.e_admin() order by f.ativo desc, f.nome
$$;
revoke all on function public.fotografos_admin() from public, anon;
grant execute on function public.fotografos_admin() to authenticated;

-- site: livre conta as vagas da empresa; o card diz que é empresa
create or replace function public.fotografos_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'nome', f.nome, 'foto', f.foto, 'fotos', f.fotos, 'videos', f.videos, 'bio', f.bio, 'qtd_fotos', f.qtd_fotos, 'qtd_videos', f.qtd_videos, 'drone', f.drone, 'prazo', f.prazo, 'obs', f.obs,
      'empresa', f.empresa,
      'valor', public.fotografo_valor(f.diaria, 15),
      'valor_x', public.fotografo_valor_x(f.diaria, 30),
      'livre', p_data is null or public.fotografo_livre(f.id, p_data) is not null)
    order by f.diaria, f.nome), '[]'::jsonb)
  from public.fotografos f
  where f.ativo and not f.oculto and f.diaria is not null and f.foto is not null
    and jsonb_array_length(f.fotos) + jsonb_array_length(f.videos) >= 2
    and f.prazo is not null and coalesce(f.qtd_fotos, 0) + coalesce(f.qtd_videos, 0) >= 1
$$;
revoke all on function public.fotografos_site(date) from public;
grant execute on function public.fotografos_site(date) to anon, authenticated;
