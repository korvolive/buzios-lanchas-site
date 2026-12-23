-- publicar: auto
-- Repasse do jet ski (Rodrigo 23/12/2026): o dono recebe 100% de uma vez, na hora em que o passeio começa
-- (antes: metade 2 h antes da saída + metade no fim do horário do jet ski). A edge asaas passou a mandar tudo no início;
-- aqui o painel do dono mostra uma data só. Repasses antigos já pela metade continuam mostrando a 2ª parte.
-- Idempotente.
create or replace function public.meus_jetski_alugueis()
returns table(jetski uuid, nome text, data date, ini time, fim time, lancha text, minutos int, cortesia_min int,
              neto numeric, situacao text, cai_em timestamp, recebido_em timestamptz,
              metade1 numeric, cai2_em timestamp, recebido2_em timestamptz)
language sql stable security definer set search_path = public as $$
  select u.jetski, j.nome, u.data, u.ini, u.fim, u.lancha, u.minutos, u.cortesia_min,
    nullif(coalesce(p.jetski_neto, u.neto), 0),
    case when p.jetski_repasse = 'asaas:enviando' or p.jetski_repasse2 = 'asaas:enviando' then 'enviando'
         when p.jetski_repasse2 = 'buzios' then 'retido'
         when p.jetski_repasse2 is not null then 'recebido'
         when p.jetski_repasse is not null and p.jetski_metade1 is null then 'recebido'   -- repasse inteiro
         when p.jetski_repasse is not null then 'metade'
         when coalesce(p.jetski_neto, u.neto, 0) = 0 then 'cortesia'
         when p.status = 'aprovado' then 'garantido'
         else 'aguardando' end,
    case when p.id is not null then public.inicio_combinado(p.data, p.horario, p.hora_ini, p.bloqueio_id) end,
    p.jetski_repasse_em,
    p.jetski_metade1,
    case when p.jetski_metade1 is not null and p.jetski_ini is not null then p.data + p.jetski_ini + make_interval(mins => coalesce(p.jetski_min, 0) + coalesce(p.jetski_cortesia, 0)) end,
    p.jetski_repasse2_em
  from public.jetski_usos u
  join public.jetskis j on j.id = u.jetski
  left join public.pedidos p on p.id = u.pedido_id
  where u.removido_em is null and u.tipo = 'uso'
    and u.data >= (now() at time zone 'America/Sao_Paulo')::date - 30
    and (j.dono = auth.uid() or public.e_admin())
  order by u.data, u.ini
$$;
revoke all on function public.meus_jetski_alugueis() from public, anon;
grant execute on function public.meus_jetski_alugueis() to authenticated, service_role;
