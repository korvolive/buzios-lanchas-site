-- publicar: auto
-- 30/12/2026 (Rodrigo, cliente final 0079, 15 pessoas): a Spartana liberou a tarde de 31/12, mas a cliente não recebeu a
-- oferta porque de manhã tinha sido "pulada" na vaga da Vem Verão (leva 12) na mesma data. liberacao_candidatos tirava da
-- lista quem foi pulado em QUALQUER lancha naquela data. Agora o pulo definitivo só exclui na MESMA lancha; quem já
-- recebeu oferta (status enviado) naquela data continua fora, para não receber duas.
-- CREATE OR REPLACE com a mesma assinatura: as permissões atuais (service_role/authenticated) ficam como estão.
create or replace function public.liberacao_candidatos(p_lancha text, p_data date)
 returns table(tel text, nome text, cotado_em timestamp with time zone, lanchas_cotadas text[], horarios_cotados text[], valor_min numeric)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
#variable_conflict use_column
declare hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not public._liberacao_pode() then raise exception 'sem permissão' using errcode = '42501'; end if;
  return query
  with q as (
    select c.tel, max(c.criado_em) ult, array_agg(distinct c.lancha) ls, array_agg(distinct c.horario) hs, min(c.valor) vmin
      from public.cotacoes_garantidas c
     where c.data = p_data and c.criado_em > now() - interval '30 days'
     group by c.tel)
  select q.tel,
         (select k.nome from public.consultas k
           where right(regexp_replace(coalesce(k.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10) and coalesce(btrim(k.nome),'') <> ''
           order by k.criado_em desc limit 1),
         q.ult, q.ls, q.hs, q.vmin
    from q
   where q.tel ~ '^\d{10,16}$'
     -- fechou alguma coisa depois (reserva nova ou futura no mesmo telefone)
     and not exists (select 1 from public.anotacoes a join public.bloqueios b on b.id = a.bloqueio_id
                      where right(regexp_replace(coalesce(a.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10)
                        and (b.criado_em > q.ult - interval '1 day' or b.data >= hoje))
     -- consulta/pré-reserva lançada depois da última cotação (já está no fluxo de reserva)
     and not exists (select 1 from public.consultas k
                      where right(regexp_replace(coalesce(k.telefone,''), '\D', '', 'g'), 10) = right(q.tel, 10)
                        and k.criado_em > q.ult - interval '1 hour')
     -- já recebeu oferta de vaga liberada para essa data (qualquer lancha), ou foi pulado em definitivo NESSA lancha
     and not exists (select 1 from public.ofertas_liberacao o
                      where right(o.tel, 10) = right(q.tel, 10) and o.data = p_data
                        and (o.status = 'enviado'
                             or (o.status = 'pulado' and o.lancha = p_lancha and coalesce(o.motivo,'') not like 'depois:%')))
   order by q.ult desc
   limit 100;
end $function$;

grant execute on function public.liberacao_candidatos(text, date) to service_role;
