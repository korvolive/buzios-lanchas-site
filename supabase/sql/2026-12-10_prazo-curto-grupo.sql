-- publicar: auto
-- 2026-12-10 (Rodrigo, caso Tomás 4 lanchas): pré-reserva de GRUPO (2+ lanchas) vence rápido, como o prazo curto do
-- relançamento: 2 h se o passeio é em 2+ dias, 1 h na véspera, 40 min no mesmo dia. Mesmas regras de horário de
-- _prazo_pre_fim (nunca vence entre 23h e 9h; se o prazo normal já é menor, fica o normal; pagamento fecha 40 min antes).
-- Usa o mecanismo já existente (_aplicar_prazo_curto: desloca bloqueios.criado_em do grupo, grava prazo_curto e
-- pedidos.pagar_ate), então painel, convite, aviso e vencimento seguem a mesma conta sem mudar mais nada.
-- Aplica em: aprovar_grupo (grupo lançado pelo Lucas/painel) e adicionar_lancha_pre_reserva (lancha somada a uma
-- pré-reserva). Somar lancha a um grupo que já está no prazo curto NÃO estica o prazo: a nova lancha herda o mesmo fim.
-- Idempotente. Desfazer: drop function _prazo_curto_grupo e tirar as duas chamadas (procure "_prazo_curto_grupo").

create or replace function public._prazo_curto_grupo(p_bid bigint)
returns timestamptz
language plpgsql security definer set search_path to 'public'
as $function$
declare g uuid; n int; pri bigint; ja timestamptz;
begin
  select grupo into g from public.anotacoes where bloqueio_id = p_bid;
  if g is null then return null; end if;
  select count(*), min(bloqueio_id) into n, pri from public.anotacoes where grupo = g;
  if n < 2 then return null; end if;
  select ate into ja from public.prazo_curto where bloqueio_id = pri;
  if ja is not null then
    -- já está no prazo curto: lancha nova herda o mesmo fim (não estica)
    insert into public.prazo_curto(bloqueio_id, ate)
      select a.bloqueio_id, ja from public.anotacoes a where a.grupo = g
      on conflict (bloqueio_id) do update set ate = excluded.ate;
    update public.bloqueios set criado_em = (select criado_em from public.bloqueios where id = pri)
     where id in (select bloqueio_id from public.anotacoes where grupo = g) and id <> pri;
    update public.pedidos set pagar_ate = ja, atualizado_em = now()
     where status = 'pendente' and bloqueio_id in (select bloqueio_id from public.anotacoes where grupo = g)
       and pagar_ate is distinct from ja;
    return ja;
  end if;
  return public._aplicar_prazo_curto(pri);
exception when others then
  raise warning 'prazo curto grupo (bloqueio %): %', p_bid, sqlerrm; -- nunca derruba a aprovação
  return null;
end $function$;
revoke all on function public._prazo_curto_grupo(bigint) from public, anon, authenticated;

do $$
declare d text; n text;
begin
  -- 1) aprovar_grupo: depois de criar as reservas e antes do convite (o convite já sai com o prazo curto)
  d := pg_get_functiondef('public.aprovar_grupo(uuid,boolean)'::regprocedure);
  if d !~ '_prazo_curto_grupo' then
    n := regexp_replace(d, $q$(perform set_config\('app\.grupo_aprov', '0', true\);)$q$,
                        $q$\1
  if cardinality(bids) >= 2 then perform public._prazo_curto_grupo(bids[1]); end if; -- grupo vence rápido (Rodrigo 2026-12-10)$q$);
    if n = d then raise exception 'prazo curto grupo: ponto de inserção não achado em aprovar_grupo'; end if;
    execute n;
  end if;

  -- 2) adicionar_lancha_pre_reserva: depois de alinhar link e prazo da principal
  d := pg_get_functiondef('public.adicionar_lancha_pre_reserva(bigint,text,integer,numeric,text)'::regprocedure);
  if d !~ '_prazo_curto_grupo' then
    n := regexp_replace(d, $q$(\n\s*return jsonb_build_object\('ok', true,)$q$,
                        $q$
  perform public._prazo_curto_grupo(nb); -- grupo vence rápido (Rodrigo 2026-12-10)\1$q$);
    if n = d then raise exception 'prazo curto grupo: ponto de inserção não achado em adicionar_lancha_pre_reserva'; end if;
    execute n;
  end if;
end $$;
