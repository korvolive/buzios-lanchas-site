-- publicar: auto
-- Janela livre REAL de cada lancha num dia (Rodrigo 24/12): a Miss Bardot alugada das 9h às 13h aparecia no painel
-- e na área do vendedor como "Livre só à tarde · 14h às 18h". Não é isso: ela está livre das 13h às 19h, e dentro
-- dessa janela o cliente escolhe quantas horas (mínimo 4h; hora a mais pela regra da hora extra).
-- A venda vai das 9h às 19h. Esta função devolve, para cada lancha, os pedaços livres de pelo menos 4h dentro
-- das 9h-19h, usando as mesmas horas reais que o banco usa para recusar sobreposição (_janela_pedida: horário
-- digitado da reserva, ou o padrão do período, tarde deslocada e manhã adiantada).
-- Hoje: o pedaço só começa 1h depois de agora (venda do dia fecha 1h antes), arredondado para a meia hora seguinte.
-- Revenda não ocupa. Noite não entra (fica fora das 9h-19h). Manutenção a tela já trata à parte.
-- Só devolve horários (nada de cliente). Quem chama: administrador, Lucas (operador), vendedor ativo ou o servidor.

create or replace function public.janelas_livres_dia(p_data date)
returns table(lancha text, hora_ini text, hora_fim text, horas numeric)
language plpgsql stable security definer set search_path to 'public' as $$
declare ini int := 540; fim int := 1140; agora int; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not (coalesce(auth.role(), '') = 'service_role' or public.e_admin()
          or coalesce(public.papel_painel() = 'operador', false)
          or exists (select 1 from public.vendedores v where v.user_id = auth.uid() and v.ativo)) then
    raise exception 'sem acesso';
  end if;
  if p_data is null or p_data < hoje then return; end if;
  if p_data = hoje then
    agora := extract(hour from now() at time zone 'America/Sao_Paulo')::int * 60
           + extract(minute from now() at time zone 'America/Sao_Paulo')::int + 60;
    ini := greatest(ini, ((agora + 29) / 30) * 30);
  end if;
  return query
  with oc as (  -- períodos ocupados de cada lancha, em minutos do dia, cortados nas 9h-19h
    select x.lancha::text l, greatest(lower(jj.j), ini) a, least(upper(jj.j), fim) b
      from public.bloqueios x
      left join public.anotacoes an on an.bloqueio_id = x.id
      cross join lateral (select public._janela_pedida(x.lancha, x.data, x.horario, an.hora_ini, an.hora_fim, x.id) j) jj
     where x.data = p_data and x.revenda is null and x.horario is distinct from 'noite' and jj.j is not null
       and lower(jj.j) < fim and upper(jj.j) > ini
  ), ls as (
    select lc.slug::text l from public.lanchas lc where coalesce(lc.ativa, true)
  ), marcos as (  -- cada lancha: começo do dia, fim de cada ocupação (livre a partir dali) e o próximo começo de ocupação
    select ls.l, m.a0 from ls cross join lateral (
      select ini a0 union all select o.b from oc o where o.l = ls.l) m
  ), gaps as (
    select mk.l, mk.a0 g0,
           least(fim, coalesce((select min(o.a) from oc o where o.l = mk.l and o.a >= mk.a0), fim)) g1
      from marcos mk
     where not exists (select 1 from oc o where o.l = mk.l and o.a <= mk.a0 and o.b > mk.a0)  -- o ponto não está dentro de outra ocupação
  )
  select distinct g.l,
         to_char(make_time(g.g0 / 60, g.g0 % 60, 0), 'HH24:MI'),
         to_char(make_time(g.g1 / 60, g.g1 % 60, 0), 'HH24:MI'),
         round((g.g1 - g.g0) / 60.0, 1)
    from gaps g
   where g.g1 - g.g0 >= 240
   order by 1, 2;
end $$;

revoke all on function public.janelas_livres_dia(date) from public, anon;
grant execute on function public.janelas_livres_dia(date) to authenticated, service_role;

-- Tarde logo depois da manhã (Rodrigo 24/12: "se ela tá alugada de 9 a 1, o cara tem que conseguir vender a partir de 1, não a partir de 2").
-- Antes a tarde só saía deslocada quando a manhã terminava entre 14h e 15h (manhã atrasada). Agora vale também para manhã que termina
-- mais cedo, a partir das 12h: manhã 9h-13h -> tarde 13h-17h (4h; hora a mais até 19h pela regra da hora extra).
-- Vale para tudo que usa o horário real do banco: site (periodos_ajustados), venda do vendedor (pedido_oferta), Lucas (janela_livre),
-- conferência de sobreposição (_choca_janela) e o gatilho que preenche a tarde sem horário (tg_anotacao_horario_real).
-- Conferido em 24/12: nenhuma tarde já marcada sem horário depois de manhã terminando antes das 14h (só Midas 28/12, com 13h-17h digitado).
-- create or replace mantém as permissões de cada função.

create or replace function public._janela_pedida(p_lancha text, p_data date, p_horario text, p_hi text, p_hf text, p_ignorar bigint default null::bigint)
returns int4range language plpgsql stable security definer set search_path to 'public' as $function$
declare fim int; j int4range;
begin
  if (public._hm_min(p_hi) is not null and public._hm_min(p_hf) is not null) or p_horario is null or p_horario not in ('tarde', 'manha') then
    return public._janela_min(p_horario, p_hi, p_hf);
  end if;
  if p_horario = 'manha' then
    j := public._manha_cedo(p_lancha, p_data, p_ignorar);
    return coalesce(j, public._janela_min(p_horario, p_hi, p_hf));
  end if;
  select max(upper(public._janela_min(b.horario, a.hora_ini, a.hora_fim))) into fim
    from public.bloqueios b left join public.anotacoes a on a.bloqueio_id = b.id
   where b.lancha = p_lancha and b.data = p_data and b.revenda is null and b.horario = 'manha' and b.id is distinct from p_ignorar;
  -- manhã terminando entre 12h e 15h (fora o padrão 14h): a tarde começa quando a manhã termina, com 4 horas
  if fim >= 720 and fim <= 900 and fim <> 840 then return int4range(fim, fim + 240); end if;
  return public._janela_min(p_horario, p_hi, p_hf);
end $function$;

create or replace function public.periodos_ajustados()
returns table(lancha text, data date, horario text, hora_ini text, hora_fim text)
language sql stable security definer set search_path to 'public' as $function$
  select b.lancha::text, b.data, x.h, to_char(x.i, 'HH24:MI'), to_char(x.f, 'HH24:MI')
  from public.bloqueios b
  join public.anotacoes a on a.bloqueio_id = b.id
  cross join lateral (select substr(a.hora_ini, 1, 5)::time ti, substr(a.hora_fim, 1, 5)::time tf) t
  cross join lateral (
    select 'tarde'::text h, t.tf i, t.tf + interval '4 hours' f
     where b.horario = 'manha' and t.tf >= time '12:00' and t.tf <= time '15:00' and t.tf <> time '14:00'
  ) x
  where b.data >= (now() at time zone 'America/Sao_Paulo')::date
    and b.revenda is null
    and b.horario = 'manha'
    and a.hora_ini ~ '^\d{1,2}:\d{2}' and a.hora_fim ~ '^\d{1,2}:\d{2}'
    and not exists (select 1 from public.bloqueios o where o.lancha = b.lancha and o.data = b.data and o.horario in (x.h, 'dia'))
  union all
  select d.lancha::text, d.data, 'manha'::text,
         to_char(make_time(lower(j) / 60, lower(j) % 60, 0), 'HH24:MI'), to_char(make_time(upper(j) / 60, upper(j) % 60, 0), 'HH24:MI')
  from (select distinct b.lancha, b.data from public.bloqueios b join public.anotacoes a on a.bloqueio_id = b.id
         where b.data >= (now() at time zone 'America/Sao_Paulo')::date and b.revenda is null and b.horario = 'tarde'
           and a.hora_ini ~ '^\s*13:\d{2}' and a.hora_fim ~ '^\s*\d{1,2}:\d{2}' and b.lancha <> 'miss-bardot') d
  cross join lateral (select public._manha_cedo(d.lancha, d.data, null) j) m
  where m.j is not null
$function$;
