-- publicar: auto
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
