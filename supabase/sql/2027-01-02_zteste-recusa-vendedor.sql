-- 02/01/2027 (Rodrigo): venda do vendedor ("Fazer uma venda" -> link para o cliente) numa lancha parceira vai para o dono aprovar.
-- Antes, quando o dono recusava, só o vendedor recebia "avise o cliente" e nenhuma outra lancha era oferecida.
-- Agora, na recusa, o servidor separa até 2 lanchas livres no mesmo horário (as mesmas de alternativas_livres: Miss Bardot
-- primeiro, mesma cidade e tipo, cabe o grupo) e cria para cada uma a venda (oferta) no nome do mesmo vendedor, com a MESMA
-- porcentagem de comissão que ele usou na venda recusada (ex.: 20% em cima de R$ 2.000 = R$ 400; na de R$ 2.500 vão R$ 500),
-- arredondada de 10 em 10 e sempre dentro do teto (30% e R$ 1.500). Lancha do próprio vendedor: comissão 0 (igual ao pedido_vendedor).
-- O cliente reserva pelo link da oferta e o pedido chega com o vendedor e a comissão, pelo caminho de sempre (pedido_oferta +
-- pedido_vendedor). O preço mostrado ao cliente é o mesmo que o pedido vai cobrar (mesma base, mesma redução da Búzios, mesmo teto).
-- Idempotente.

alter table public.ofertas add column if not exists recusa_pedido bigint;
alter table public.ofertas add column if not exists recusa_preco numeric;
comment on column public.ofertas.recusa_pedido is 'pedido recusado pelo dono que gerou esta oferta automática para o vendedor (02/01/2027)';

create or replace function public._recusa_ofertas_vendedor(p_pedido bigint)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare p public.pedidos%rowtype; v public.vendedores%rowtype; oo public.ofertas%rowtype;
        pct numeric; horas boolean; hi text; hf text; x jsonb; sl text; tab numeric; base numeric; val numeric; com numeric;
        novo uuid; dono_dele boolean; saida jsonb := '[]'::jsonb;
begin
  select * into p from public.pedidos where id = p_pedido;
  if p.id is null or p.vendedor is null then return null; end if;
  select * into v from public.vendedores where user_id = p.vendedor and ativo;
  if v.user_id is null or v.codigo is null then return null; end if;
  -- a porcentagem que o vendedor usou na venda recusada (comissão / valor sem a comissão)
  pct := case when p.preco_base > 0 and p.preco_cliente > p.preco_base then (p.preco_cliente - p.preco_base) / p.preco_base else 0 end;
  -- venda com horas a mais (5h/6h, oferta com valor e horário): as opções saem com as mesmas horas
  if p.oferta is not null then select * into oo from public.ofertas where id = p.oferta; end if;
  horas := oo.id is not null and oo.valor > 0 and oo.hora_ini is not null and oo.hora_fim is not null and p.horario in ('manha', 'tarde');
  hi := case when horas then oo.hora_ini end; hf := case when horas then oo.hora_fim end;
  for x in select * from jsonb_array_elements(coalesce(public.alternativas_livres(p.lancha, p.data, p.horario, p.pessoas,
                                                           coalesce(hi, p.hora_ini), coalesce(hf, p.hora_fim), 8), '[]'::jsonb)) loop
    exit when jsonb_array_length(saida) >= 2;
    sl := x->>'slug';
    if sl is null or not public._vendedor_vende_lancha(v.user_id, sl) then continue; end if;
    if horas and not public._hora_extra_janela_ok(p.data, p.horario, hi, hf) then continue; end if;
    tab := public.preco_tabela(sl, p.data, p.horario);
    if not (tab > 0) then continue; end if;
    dono_dele := exists (select 1 from public.donos d where d.user_id = v.user_id and d.lancha = sl);
    base := tab;
    -- mesma redução da Búzios que o pedido_vendedor aplica (não vale para parceiro, Miss Bardot nem lancha do próprio vendedor)
    if not coalesce(v.parceiro, false) and coalesce(v.bz_pct, 100) < 100 and not dono_dele then
      base := tab - coalesce(public._bz_reducao(sl, p.data, p.horario, v.bz_pct), 0);
    end if;
    val := case when horas then public._preco_horas_cliente(sl, p.horario, hi, hf, base) else base end;
    if not (val > 0) or (horas and not (val > base)) then continue; end if;
    com := case when dono_dele then 0 else least(round(val * pct / 10) * 10, public._teto_comissao_manual(val)) end;
    insert into public.ofertas (lancha, data, horario, hora_ini, hora_fim, pessoas, valor, criado_por, vendedor, comissao, recusa_pedido, recusa_preco)
      values (sl, p.data, p.horario, hi, hf, nullif(p.pessoas, 0), case when horas then val end, v.user_id, v.user_id, com, p.id, val + com)
      returning id into novo;
    saida := saida || jsonb_build_object('slug', sl, 'nome', x->>'nome', 'cap', (x->>'cap')::int, 'preco', val + com,
      'comissao', com, 'oferta', novo, 'vcod', v.codigo, 'hora_ini', hi, 'hora_fim', hf);
  end loop;
  return saida;
end $function$;
revoke all on function public._recusa_ofertas_vendedor(bigint) from public, anon, authenticated;
grant execute on function public._recusa_ofertas_vendedor(bigint) to service_role;

-- recusa do dono: pedido de vendedor leva as opções já como venda do vendedor (o resto igual à versão de 01/12)
create or replace function public.dono_recusar(tok uuid, p_motivo text default null, p_ate date default null, p_obs text default null)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare a public.aprovacoes_dono%rowtype; c public.consultas%rowtype; p public.pedidos%rowtype; cl public.clientes%rowtype;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        mot text := case when p_motivo in ('ocupado', 'manutencao', 'outro') then p_motivo end;
        obs text := nullif(left(btrim(regexp_replace(regexp_replace(coalesce(p_obs, ''), '[[:cntrl:]]+', ' ', 'g'), '\s+', ' ', 'g')), 200), '');
        bl jsonb; ops jsonb;
begin
  if mot is distinct from 'outro' then obs := null; end if;
  select * into a from public.aprovacoes_dono where token = tok for update;
  if a.id is null then return jsonb_build_object('estado', 'invalido'); end if;
  if not exists (select 1 from public.donos d where d.user_id = a.dono and d.lancha = a.lancha) then return jsonb_build_object('estado', 'invalido'); end if;
  if a.consulta_id is null and a.pedido_id is not null then
    select * into p from public.pedidos where id = a.pedido_id for update;
    if p.id is null or p.status <> 'pendente' or p.sinal_liberado_em is not null or p.bloqueio_id is not null or p.data < hoje then
      return public.dono_aprovacao_ver(tok);
    end if;
    update public.pedidos set status = 'recusado', motivo = 'ocupado', atualizado_em = now() where id = p.id;
    update public.aprovacoes_dono set resposta = 'recusou', respondido_em = now(), motivo = mot, motivo_obs = obs where id = a.id;
    bl := public._recusa_bloqueia(a.id, a.dono, p.lancha, p.data, p.horario, mot, p_ate);
    select * into cl from public.clientes where user_id = p.cliente;
    -- (02/01/2027) venda do vendedor: as opções já são vendas dele, com a mesma % (se der erro, cai nas opções de sempre)
    if p.vendedor is not null then
      begin ops := public._recusa_ofertas_vendedor(p.id);
      exception when others then raise warning 'recusa ofertas vendedor %: %', p.id, sqlerrm; ops := null; end;
    end if;
    if ops is null then ops := public.alternativas_livres(p.lancha, p.data, p.horario, p.pessoas, p.hora_ini, p.hora_fim, 2); end if;
    return jsonb_build_object('estado', 'recusou', 'pedido', p.id, 'lancha', p.lancha, 'data', p.data, 'horario', p.horario,
      'hora_ini', p.hora_ini, 'hora_fim', p.hora_fim, 'pessoas', p.pessoas, 'nome', cl.nome, 'telefone', cl.whatsapp, 'lang', null,
      'pais', cl.pais, 'vendedor', p.vendedor, 'motivo', mot, 'obs', obs, 'opcoes', ops) || bl;
  end if;
  select * into c from public.consultas where id = a.consulta_id for update;
  if c.id is null or c.recusada_em is not null or c.data < hoje then
    return public.dono_aprovacao_ver(tok);
  end if;
  update public.consultas set recusada_em = now(), recusa_auto = false, recusa_dono = true where id = c.id;
  update public.aprovacoes_dono set resposta = 'recusou', respondido_em = now(), motivo = mot, motivo_obs = obs where id = a.id;
  bl := public._recusa_bloqueia(a.id, a.dono, c.lancha, c.data, c.horario, mot, p_ate);
  return jsonb_build_object('estado', 'recusou', 'consulta', c.id, 'lancha', c.lancha, 'data', c.data, 'horario', c.horario,
    'hora_ini', c.hora_ini, 'hora_fim', c.hora_fim, 'pessoas', c.pessoas, 'nome', c.nome, 'telefone', c.telefone, 'lang', c.lang,
    'pais', c.pais, 'vendedor', c.vendedor, 'criado_por', c.criado_por, 'motivo', mot, 'obs', obs,
    'opcoes', public.alternativas_livres(c.lancha, c.data, c.horario, c.pessoas, c.hora_ini, c.hora_fim, 2)) || bl;
end $function$;
revoke all on function public.dono_recusar(uuid, text, date, text) from public, anon, authenticated;
grant execute on function public.dono_recusar(uuid, text, date, text) to service_role;

-- Área do vendedor: vendas dele que o dono recusou (próximos dias), com as opções já prontas para mandar ao cliente.
-- Some quando o cliente já fez o pedido por uma das opções. Só o próprio vendedor vê.
create or replace function public.vendedor_recusas()
 returns table(pedido bigint, lancha text, data date, horario text, hora_ini text, hora_fim text, pessoas integer,
               cliente_nome text, cliente_whatsapp text, motivo text, respondido_em timestamptz, cliente_avisado boolean, opcoes jsonb)
 language sql stable security definer set search_path to 'public'
as $function$
  select p.id, p.lancha, p.data, p.horario, p.hora_ini, p.hora_fim, p.pessoas, c.nome, c.whatsapp, a.motivo, a.respondido_em,
         coalesce(a.envio, '') = 'recusa:texto',
         coalesce((select jsonb_agg(jsonb_build_object('slug', f.lancha, 'nome', l.nome, 'preco', f.recusa_preco, 'comissao', f.comissao,
                     'oferta', f.id, 'hora_ini', f.hora_ini, 'hora_fim', f.hora_fim) order by case when f.lancha = 'miss-bardot' then 0 else 1 end, f.criado_em)
                     from public.ofertas f left join public.lanchas l on l.slug = f.lancha
                    where f.recusa_pedido = p.id and f.vendedor = auth.uid()), '[]'::jsonb)
    from public.pedidos p
    join public.aprovacoes_dono a on a.pedido_id = p.id and a.resposta = 'recusou'
    left join public.clientes c on c.user_id = p.cliente
   where p.vendedor = auth.uid() and p.status = 'recusado'
     and p.data >= (now() at time zone 'America/Sao_Paulo')::date
     and a.respondido_em > now() - interval '7 days'
     and not exists (select 1 from public.pedidos q where q.cliente = p.cliente and q.id <> p.id and q.data = p.data
                       and q.criado_em >= a.respondido_em and q.status in ('pendente', 'aprovado'))
   order by a.respondido_em desc
   limit 20;
$function$;
revoke all on function public.vendedor_recusas() from public, anon;
grant execute on function public.vendedor_recusas() to authenticated;

-- ================= TESTE (tudo desfeito no fim: raise exception) =================
create or replace function pg_temp.como(uid text) returns void language sql as $$
  select set_config('request.jwt.claims', case when uid = 'service' then '{"role":"service_role"}' else json_build_object('sub', uid, 'role', 'authenticated')::text end, true),
         set_config('request.jwt.claim.sub', case when uid = 'service' then '' else uid end, true),
         set_config('request.jwt.claim.role', case when uid = 'service' then 'service_role' else 'authenticated' end, true),
         set_config('role', case when uid = 'a82d0149-8041-4a18-8928-b7c4267fb99e' then 'authenticated' else 'postgres' end, true); $$;
grant execute on function pg_temp.como(text) to authenticated;
create or replace function pg_temp.res(o jsonb) returns text language sql as $$
  select coalesce(string_agg(coalesce(e->>'slug','?')||':'||coalesce(e->>'preco','-')||'/'||coalesce(e->>'comissao','-')||coalesce(' '||(e->>'hora_ini')||'-'||(e->>'hora_fim'),'')||case when e ? 'oferta' then '' else ' SEM-OFERTA' end, '; '), '[]') from jsonb_array_elements(coalesce(o,'[]')) e $$;
alter table public.aprovacoes_dono disable trigger a00_aprov_dono_sem_teste;
update public.clientes set whatsapp_ok_em = coalesce(whatsapp_ok_em, now()) where user_id = 'a82d0149-8041-4a18-8928-b7c4267fb99e';
update public.pedidos set status = 'cancelado' where cliente = 'a82d0149-8041-4a18-8928-b7c4267fb99e' and status = 'pendente';

do $t$
declare
  cli uuid := 'a82d0149-8041-4a18-8928-b7c4267fb99e';
  daniel uuid := 'df7c5ab4-ad13-47e9-b2ec-4164c58e0991'; rose uuid := 'a6282afb-5dd7-43b4-9fe6-d5ec89b64f6a';
  donospart uuid := '9260e376-3fed-41a3-b497-ceaf1f3b41d8'; pousada uuid := 'e4ea7670-2a8e-4291-880f-4a553cfa07c6'; casa uuid := '8fb10df8-ade9-411f-95b0-c6cf99e5afea';
  dono_g uuid := '9bdc045f-d3d0-45ce-9969-bd25a815e879';
  d date := '2027-03-16'; res jsonb := '{}'; caso jsonb; o uuid; pid bigint; pid2 bigint; tk uuid; r jsonb; x jsonb; op jsonb; vend text; hi text; hf text;
begin
  -- ---------- caso A: vendedor comum, 20%, lancha parceira recusada ----------
  begin
    caso := '{}';
    perform pg_temp.como(daniel::text);
    o := public.oferta_vendedor('gratidao', d, 'manha', 6, 416);
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'manha', 6, o, 'DANIEL450') returning id into pid;
    select jsonb_build_object('base', preco_base, 'cliente', preco_cliente, 'vend', vendedor = daniel, 'pct', acrescimo_pct) into x from pedidos where id = pid;
    caso := caso || jsonb_build_object('original', x);
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('estado', r->'estado', 'opcoes', pg_temp.res(r->'opcoes'), 'st', (select status from pedidos where id = pid));
    perform pg_temp.como(daniel::text);
    caso := caso || jsonb_build_object('recusas_vend', (select count(*) from public.vendedor_recusas()), 'recusas_vend_ops', pg_temp.res((select opcoes from public.vendedor_recusas() limit 1)));
    perform pg_temp.como(casa::text);
    caso := caso || jsonb_build_object('recusas_outro_vend', (select count(*) from public.vendedor_recusas()));
    -- cliente reserva pela opção parceira (2ª)
    op := r->'opcoes'->1;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values (op->>'slug', d, 'manha', 6, (op->>'oferta')::uuid, op->>'vcod') returning id into pid2;
    select jsonb_build_object('lancha', lancha, 'base', preco_base, 'cliente', preco_cliente, 'esperado', op->'preco', 'vend', vendedor = daniel, 'sinal', sinal_liberado_em is not null, 'st', status) into x from pedidos where id = pid2;
    caso := caso || jsonb_build_object('reserva_parceira', x);
    perform pg_temp.como(daniel::text);
    caso := caso || jsonb_build_object('recusas_depois', (select count(*) from public.vendedor_recusas()));
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('A', caso);

  -- ---------- caso A2: mesma venda, cliente escolhe a Miss Bardot ----------
  begin
    caso := '{}';
    perform pg_temp.como(daniel::text); o := public.oferta_vendedor('gratidao', d, 'manha', 6, 416);
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'manha', 6, o, 'DANIEL450') returning id into pid;
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    op := r->'opcoes'->0;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values (op->>'slug', d, 'manha', 6, (op->>'oferta')::uuid, op->>'vcod') returning id into pid2;
    select jsonb_build_object('lancha', lancha, 'base', preco_base, 'cliente', preco_cliente, 'esperado', op->'preco', 'vend', vendedor = daniel, 'sinal_liberado', sinal_liberado_em is not null, 'st', status, 'bloqueio', bloqueio_id is not null) into x from pedidos where id = pid2;
    caso := caso || jsonb_build_object('reserva_mb', x);
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('A2', caso);

  -- ---------- caso B: vendedor com redução da Búzios (bz_pct 70) ----------
  begin
    caso := '{}';
    perform pg_temp.como(rose::text); o := public.oferta_vendedor('gratidao', d, 'manha', 6, 300);
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'manha', 6, o, 'ROSE71') returning id into pid;
    select jsonb_build_object('base', preco_base, 'cliente', preco_cliente, 'pct', acrescimo_pct) into x from pedidos where id = pid;
    caso := caso || jsonb_build_object('original', x);
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('opcoes', pg_temp.res(r->'opcoes'), 'bzred_spartana', public._bz_reducao('spartana', d, 'manha', 70));
    op := r->'opcoes'->1;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values (op->>'slug', d, 'manha', 6, (op->>'oferta')::uuid, op->>'vcod') returning id into pid2;
    select jsonb_build_object('lancha', lancha, 'base', preco_base, 'cliente', preco_cliente, 'esperado', op->'preco', 'vend', vendedor = rose) into x from pedidos where id = pid2;
    caso := caso || jsonb_build_object('reserva_parceira', x);
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('B', caso);

  -- ---------- caso C: venda com horas a mais (tarde 14h-19h) ----------
  begin
    caso := '{}';
    perform pg_temp.como(daniel::text); o := public.oferta_vendedor_horas('gratidao', d, 'tarde', 6, 500, '14:00', '19:00');
    caso := caso || jsonb_build_object('oferta_orig', (select jsonb_build_object('valor', valor, 'hi', hora_ini, 'hf', hora_fim) from ofertas where id = o));
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'tarde', 6, o, 'DANIEL450') returning id into pid;
    select jsonb_build_object('base', preco_base, 'cliente', preco_cliente, 'hi', hora_ini, 'hf', hora_fim) into x from pedidos where id = pid;
    caso := caso || jsonb_build_object('original', x);
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'tarde') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('opcoes', pg_temp.res(r->'opcoes'));
    op := r->'opcoes'->1;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values (op->>'slug', d, 'tarde', 6, (op->>'oferta')::uuid, op->>'vcod') returning id into pid2;
    select jsonb_build_object('lancha', lancha, 'base', preco_base, 'cliente', preco_cliente, 'esperado', op->'preco', 'hi', hora_ini, 'hf', hora_fim) into x from pedidos where id = pid2;
    caso := caso || jsonb_build_object('reserva_parceira', x);
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('C', caso);

  -- ---------- caso D: comissão no máximo (30%) ----------
  begin
    caso := '{}';
    perform pg_temp.como(daniel::text); o := public.oferta_vendedor('gratidao', d, 'manha', 6, 624);
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'manha', 6, o, 'DANIEL450') returning id into pid;
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('opcoes', pg_temp.res(r->'opcoes'));
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('D', caso);

  -- ---------- caso E: pedido sem vendedor (não muda nada) ----------
  begin
    caso := '{}';
    perform pg_temp.como('service'); delete from cliente_vendedor where cliente = cli;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas) values ('gratidao', d, 'manha', 6) returning id into pid;
    caso := caso || jsonb_build_object('vend', (select vendedor from pedidos where id = pid));
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('opcoes', pg_temp.res(r->'opcoes'), 'ofertas_criadas', (select count(*) from ofertas where recusa_pedido = pid));
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('E', caso);

  -- ---------- caso F: vendedor que é dono de uma das opções (Spartana) ----------
  begin
    caso := '{}';
    perform pg_temp.como(donospart::text); o := public.oferta_vendedor('gratidao', d, 'manha', 6, 416);
    select codigo into vend from vendedores where user_id = donospart;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'manha', 6, o, vend) returning id into pid;
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('opcoes', pg_temp.res(r->'opcoes'));
    op := (select e from jsonb_array_elements(r->'opcoes') e where e->>'slug' = 'spartana');
    if op is not null then
      perform pg_temp.como(cli::text);
      insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('spartana', d, 'manha', 6, (op->>'oferta')::uuid, op->>'vcod') returning id into pid2;
      select jsonb_build_object('base', preco_base, 'cliente', preco_cliente, 'esperado', op->'preco') into x from pedidos where id = pid2;
      caso := caso || jsonb_build_object('reserva_propria', x);
    end if;
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('F', caso);

  -- ---------- caso G: parceiro (QR) com venda direta ----------
  begin
    caso := '{}';
    perform pg_temp.como(pousada::text); o := public.oferta_vendedor('gratidao', d, 'manha', 6, 200);
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values ('gratidao', d, 'manha', 6, o, 'POUSADA94') returning id into pid;
    caso := caso || jsonb_build_object('original', (select jsonb_build_object('base', preco_base, 'cliente', preco_cliente, 'desc', desc_parceiro) from pedidos where id = pid));
    perform pg_temp.como('service');
    insert into aprovacoes_dono (token, pedido_id, dono, lancha, data, horario) values (gen_random_uuid(), pid, dono_g, 'gratidao', d, 'manha') returning token into tk;
    r := public.dono_recusar(tk, 'ocupado', null, null);
    caso := caso || jsonb_build_object('opcoes', pg_temp.res(r->'opcoes'));
    op := r->'opcoes'->1;
    perform pg_temp.como(cli::text);
    insert into pedidos (lancha, data, horario, pessoas, oferta, vendedor_cod) values (op->>'slug', d, 'manha', 6, (op->>'oferta')::uuid, op->>'vcod') returning id into pid2;
    caso := caso || jsonb_build_object('reserva_parceira', (select jsonb_build_object('base', preco_base, 'cliente', preco_cliente, 'esperado', op->'preco', 'desc', desc_parceiro) from pedidos where id = pid2));
    raise exception 'fim';
  exception when others then
    if sqlerrm <> 'fim' then caso := caso || jsonb_build_object('ERRO', sqlerrm); end if;
  end;
  res := res || jsonb_build_object('G', caso);

  raise exception 'RESULTADO %', res;
end $t$;
