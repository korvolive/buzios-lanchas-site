-- publicar: auto
-- 01/12/2026 (Rodrigo): quando o dono recusa uma pré-reserva na página /aprovar/, a lancha dele fica bloqueada naquela data,
-- sem nome nem dado do cliente (igual ao bloqueio que o próprio dono faz no calendário), para o Lucas e o site não tentarem
-- vender de novo um horário que já está vendido. Na recusa o dono escolhe o motivo:
--   * ocupado    -> bloqueia a lancha no horário do pedido (bloqueios sem anotação, criado_por = o dono);
--   * manutencao -> marca manutenção de data até p_ate (padrão: só aquele dia; no máximo 366 dias). Se já houver manutenção
--                   encostando no período, ela é estendida. Sem vaga de manutenção (limite de 3), bloqueia só o horário;
--   * outro      -> não bloqueia; o texto curto do dono (p_obs) fica para o Lucas/vigia oferecerem outra opção.
-- Nunca vale para Miss Bardot nem lancha de reserva automática. O dono desbloqueia no calendário do app, se quiser.
-- Sem motivo (página antiga em cache): recusa como antes, sem bloquear.

alter table public.aprovacoes_dono add column if not exists motivo text;
alter table public.aprovacoes_dono add column if not exists motivo_obs text;
alter table public.aprovacoes_dono add column if not exists bloqueio_id bigint;
alter table public.aprovacoes_dono add column if not exists manutencao_id bigint;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'aprovacoes_dono_motivo_check') then
    alter table public.aprovacoes_dono add constraint aprovacoes_dono_motivo_check
      check (motivo is null or motivo in ('ocupado', 'manutencao', 'outro'));
  end if;
end $$;

-- bloqueio/manutenção da recusa. Só chamada de dentro de dono_recusar (security definer).
create or replace function public._recusa_bloqueia(p_aid bigint, p_dono uuid, p_lancha text, p_data date, p_horario text,
                                                   p_motivo text, p_ate date)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v_ate date; m public.manutencoes%rowtype; mid bigint; bid bigint;
begin
  if p_motivo is null or p_motivo not in ('ocupado', 'manutencao') or p_data is null or p_horario is null then return '{}'::jsonb; end if;
  if p_lancha = 'miss-bardot' or exists (select 1 from public.lanchas l where l.slug = p_lancha and coalesce(l.reserva_auto, false)) then
    return jsonb_build_object('bloqueio', 'nao');
  end if;

  if p_motivo = 'manutencao' then
    v_ate := least(greatest(coalesce(p_ate, p_data), p_data), p_data + 366);
    select * into m from public.manutencoes x where x.lancha = p_lancha and x.de <= v_ate + 1 and x.ate >= p_data - 1 order by x.de limit 1;
    begin
      if m.id is not null then
        if m.de <= p_data and m.ate >= v_ate then
          mid := m.id;
        else
          update public.manutencoes set de = least(de, p_data), ate = greatest(ate, v_ate) where id = m.id returning id into mid;
        end if;
      else
        insert into public.manutencoes (lancha, de, ate, criado_por) values (p_lancha, p_data, v_ate, p_dono) returning id into mid;
      end if;
    exception when others then mid := null; -- outra manutenção no meio ou já tem 3 marcadas: cai no bloqueio do horário
    end;
    if mid is not null then
      update public.aprovacoes_dono set manutencao_id = mid where id = p_aid;
      select * into m from public.manutencoes where id = mid;
      return jsonb_build_object('bloqueio', 'manutencao', 'mnt_de', m.de, 'mnt_ate', m.ate,
        'passeios', (select count(*) from public.bloqueios b where b.lancha = p_lancha and b.data between m.de and m.ate and b.revenda is null));
    end if;
  end if;

  -- data ocupada (ou manutenção sem vaga): bloqueia só o horário do pedido
  if exists (select 1 from public.manutencoes x where x.lancha = p_lancha and x.de <= p_data and p_data <= x.ate) then
    return jsonb_build_object('bloqueio', 'ja');
  end if;
  if exists (select 1 from public.bloqueios b where b.lancha = p_lancha and b.data = p_data and b.revenda is null
               and public.choca_horario(b.horario, p_horario)) then
    return jsonb_build_object('bloqueio', 'ja');
  end if;
  begin
    insert into public.bloqueios (lancha, data, horario, criado_por) values (p_lancha, p_data, p_horario, p_dono)
      on conflict (lancha, data, horario) do nothing returning id into bid;
  exception when others then
    raise warning 'recusa bloqueio %: %', p_aid, sqlerrm;
    return jsonb_build_object('bloqueio', 'falhou');
  end;
  if bid is null then return jsonb_build_object('bloqueio', 'nao'); end if;
  -- o gatilho bloqueio_trazido_por copia o vendedor/Lucas da consulta; bloqueio do dono não tem quem trouxe cliente
  update public.bloqueios set trazido_por = null where id = bid;
  update public.aprovacoes_dono set bloqueio_id = bid where id = p_aid;
  return jsonb_build_object('bloqueio', 'ok');
end $function$;
revoke all on function public._recusa_bloqueia(bigint, uuid, text, date, text, text, date) from public, anon, authenticated;

drop function if exists public.dono_recusar(uuid);
create or replace function public.dono_recusar(tok uuid, p_motivo text default null, p_ate date default null, p_obs text default null)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare a public.aprovacoes_dono%rowtype; c public.consultas%rowtype; p public.pedidos%rowtype; cl public.clientes%rowtype;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        mot text := case when p_motivo in ('ocupado', 'manutencao', 'outro') then p_motivo end;
        obs text := nullif(left(btrim(regexp_replace(regexp_replace(coalesce(p_obs, ''), '[[:cntrl:]]+', ' ', 'g'), '\s+', ' ', 'g')), 200), '');
        bl jsonb;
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
    return jsonb_build_object('estado', 'recusou', 'pedido', p.id, 'lancha', p.lancha, 'data', p.data, 'horario', p.horario,
      'hora_ini', p.hora_ini, 'hora_fim', p.hora_fim, 'pessoas', p.pessoas, 'nome', cl.nome, 'telefone', cl.whatsapp, 'lang', null,
      'pais', cl.pais, 'vendedor', p.vendedor, 'motivo', mot, 'obs', obs,
      'opcoes', public.alternativas_livres(p.lancha, p.data, p.horario, p.pessoas, p.hora_ini, p.hora_fim, 2)) || bl;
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

-- o Lucas/vigia (ponte, rpc do operador) passam a ver o motivo da recusa e o texto do dono em "outro motivo"
drop function if exists public.recusas_dono_cliente(text, integer);
create or replace function public.recusas_dono_cliente(p_tel8 text, p_dias integer default 14)
 returns table(consulta_id bigint, lancha text, data date, horario text, respondido_em timestamptz, envio text, envio_texto text,
               opcoes jsonb, wa_msg_id text, demora_texto text, demora_opcoes jsonb, demora_wa_msg_id text,
               motivo text, motivo_obs text, bloqueada boolean)
 language sql stable security definer set search_path to 'public'
as $function$
  select a.consulta_id, a.lancha, a.data, a.horario, a.respondido_em, a.envio, a.envio_texto, a.opcoes, a.wa_msg_id,
         a.demora_texto, a.demora_opcoes, a.demora_wa_msg_id,
         a.motivo, a.motivo_obs, (a.bloqueio_id is not null or a.manutencao_id is not null)
    from public.aprovacoes_dono a
   where public.painel_le_atend()
     and p_tel8 ~ '^[0-9]{8}$'
     and a.tel_fim = p_tel8
     and coalesce(a.respondido_em, a.criado_em) > now() - make_interval(days => least(greatest(coalesce(p_dias, 14), 1), 60))
     and (a.resposta = 'recusou' or a.demora_texto is not null)
   order by coalesce(a.respondido_em, a.criado_em);
$function$;
revoke all on function public.recusas_dono_cliente(text, integer) from public, anon;
grant execute on function public.recusas_dono_cliente(text, integer) to authenticated;
