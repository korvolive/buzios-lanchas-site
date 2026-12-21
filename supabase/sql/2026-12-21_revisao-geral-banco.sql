-- publicar: auto
-- Revisão geral do código (2026-12-21). Tudo idempotente; nenhuma função é apagada (só create or replace), então as permissões ficam como estão.
--
-- 1. Passeio que atravessa a meia-noite (virada 22h às 5h) era dado como terminado às 5h do PRÓPRIO dia 31/12:
--    auto_confirmar_fora marcava "aconteceu" 17 h antes do embarque, gerar_cupons soltava o cupom de retorno e
--    passeio_terminou liberava a avaliação. Agora o fim é um instante: hora_fim <= hora_ini cai no dia seguinte.
-- 2. "Hoje" pelo relógio do banco (UTC) virava o dia às 21h de Brasília: o passeio da virada sumia do app do
--    marinheiro e do ajudante às 21h de 31/12; jetski e alteração de pedido do próprio dia davam erro depois das 21h.
-- 3. Dono aprova pelo link: a pré-reserva anterior do mesmo cliente não era solta (a função exigia administrador
--    ou operador logado e o erro era engolido). Passa a aceitar a marca app.auto_op, que o dono_aprovar já liga.
-- 4. Passeio acima de R$ 9.999 (virada com acréscimo de vendedor ou hora extra) não entrava na agenda: o cliente
--    podia pagar e a reserva falhar. O teto do banco sobe para R$ 19.999 (a digitação à mão no painel segue em R$ 9.999).
-- 5. Virar crédito sem digitar o valor deixava de fora os kits de pesca pagos.

-- fim do passeio no horário de Brasília (sem fuso): hora_fim combinada, senão o fim padrão do período; a noite termina às 5h do dia seguinte
create or replace function public._passeio_fim(d date, h text, hi text, hf text)
returns timestamp language sql immutable set search_path to 'public' as $$
  select case
    when coalesce(hf, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]' then
      d + case h when 'manha' then interval '14 hours' when 'tarde' then interval '18 hours' when 'dia' then interval '17 hours' else interval '29 hours' end
    else d + left(hf, 5)::time
         + case when coalesce(hi, '') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]'
                then case when left(hf, 5)::time <= left(hi, 5)::time then interval '1 day' else interval '0' end
                when h = 'noite' and left(hf, 5)::time < time '12:00' then interval '1 day'
                else interval '0' end
  end
$$;
revoke all on function public._passeio_fim(date, text, text, text) from public, anon, authenticated;
grant execute on function public._passeio_fim(date, text, text, text) to service_role;

create or replace function public.auto_confirmar_fora()
 returns integer
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare agora timestamp := (now() at time zone 'America/Sao_Paulo'); hoje date := agora::date; n integer;
begin
  insert into public.realizados (bloqueio_id, aconteceu, por, quitado)
  select b.id, true, null, null
    from public.bloqueios b
    join public.anotacoes a on a.bloqueio_id = b.id
   where coalesce(a.origem, 'fora') <> 'buzios'
     and b.data >= greatest(date '2026-10-21', hoje - 3)
     and b.data <= hoje
     and not exists (select 1 from public.realizados r where r.bloqueio_id = b.id)
     and agora >= public._passeio_fim(b.data, b.horario, a.hora_ini, a.hora_fim)
  on conflict (bloqueio_id) do nothing;
  get diagnostics n = row_count;
  return n;
end $function$;

create or replace function public.passeio_terminou(bid bigint)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce((select public._passeio_fim(b.data, b.horario, a.hora_ini, a.hora_fim) <= (now() at time zone 'America/Sao_Paulo')
    from public.bloqueios b left join public.anotacoes a on a.bloqueio_id = b.id where b.id = bid), false);
$function$;

-- trocas pontuais no texto vivo das funções (o resto de cada uma fica exatamente como está)
do $$
declare
  r record; d text;
  sp constant text := '(now() at time zone ''America/Sao_Paulo'')::date';
begin
  for r in select * from (values
    ('public.gerar_cupons(uuid)',
     'and (b.data + coalesce(nullif(a.hora_fim,'''')::time, case b.horario when ''manha'' then time ''14:00'' when ''tarde'' then time ''18:00'' when ''dia'' then time ''17:00'' else time ''23:59'' end)) at time zone ''America/Sao_Paulo'' < now()',
     'and public._passeio_fim(b.data, b.horario, a.hora_ini, a.hora_fim) at time zone ''America/Sao_Paulo'' < now()'),
    ('public.passeios_marinheiro_v2()',
     'where b.data >= current_date and (coalesce(m.fixo,false)',
     'where b.data >= ' || sp || ' - (case when b.horario = ''noite'' then 1 else 0 end) and (coalesce(m.fixo,false)'),
    ('public.passeios_ajudante()',
     'where a.ajudante_id = auth.uid() and b.data >= current_date',
     'where a.ajudante_id = auth.uid() and b.data >= ' || sp || ' - (case when b.horario = ''noite'' then 1 else 0 end)'),
    ('public.recusar_passeio(bigint)',
     'and a.marinheiro = auth.uid() and b.data >= current_date',
     'and a.marinheiro = auth.uid() and b.data >= ' || sp),
    ('public.jetski_marcar(uuid, date, time without time zone, time without time zone, text, text, text)',
     'if p_data < current_date or p_data > current_date + 730',
     'if p_data < ' || sp || ' or p_data > ' || sp || ' + 730'),
    ('public.alterar_pedido(bigint, text, text, text, numeric, numeric)',
     'or p.data < current_date then',
     'or p.data < ' || sp || ' then'),
    ('public._cancelar_pre_reserva_base(bigint)',
     'if not (public.e_admin() or coalesce(public.papel_painel() = ''operador'', false)) then raise exception ''Sem permissão''; end if;',
     'if not (public.e_admin() or coalesce(public.papel_painel() = ''operador'', false) or coalesce(current_setting(''app.auto_op'', true), '''') = ''1'') then raise exception ''Sem permissão''; end if;'),
    ('public.virar_credito(bigint, date, numeric)',
     'and p.mercado_valor > 0 and p.mercado_repasse is null), 0));',
     'and p.mercado_valor > 0 and p.mercado_repasse is null), 0) + coalesce((select sum(p.pesca_valor) from public.pedidos p where p.bloqueio_id = bid and p.status in (''aprovado'', ''pendente'') and p.pesca_valor > 0), 0));')
  ) as t(fn, de, para) loop
    d := pg_get_functiondef(r.fn::regprocedure);
    if position(r.para in d) > 0 then continue; end if; -- já aplicado
    if position(r.de in d) = 0 then raise exception 'revisao-geral: trecho não encontrado em %', r.fn; end if;
    execute replace(d, r.de, r.para);
  end loop;
end $$;

-- teto do valor do passeio na agenda: R$ 19.999 (era R$ 9.999)
alter table public.anotacoes drop constraint if exists anotacoes_valor_max;
alter table public.anotacoes add constraint anotacoes_valor_max check (valor is null or valor <= 19999);
alter table public.anotacoes drop constraint if exists anotacoes_sinal_max;
alter table public.anotacoes add constraint anotacoes_sinal_max check (sinal is null or sinal <= 19999);
