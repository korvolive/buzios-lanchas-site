-- publicar: auto
-- Rodrigo 2026-12-24: escala de navios de cruzeiro em Búzios (PDF "ESCALAS BÚZIOS COMPLETA", temporada 2026/2027).
-- Navio no Píer do Centro: não dá para embarcar no Píer do Centro; navio no Porto Veleiro: não dá para embarcar no Porto Veleiro.
-- O Píer do Golfinho nunca recebe navio, está sempre livre (Rodrigo prefere ele: o Píer do Centro é público e vira confusão).
-- Toda reserva (bloqueio + anotação) de lancha de Búzios marcada para embarcar num píer que tem navio no mesmo dia, em horário
-- que cruza a estadia do navio, entra na fila public.avisos_navio; a função aviso-navio manda push e e-mail aos administradores
-- para o Rodrigo trocar o local. Cron de 15 em 15 min (pega reserva nova, troca de data/local e navio novo na escala).
-- Nada muda sozinho na reserva e nada vai ao cliente. Idempotente.

create table if not exists public.navios_escala (
  id bigint generated always as identity primary key,
  data date not null,
  chegada time not null,
  partida time not null,
  navio text not null,
  pier text not null check (pier in ('centro', 'porto_veleiro')),
  criado_em timestamptz not null default now()
);
create unique index if not exists navios_escala_um on public.navios_escala (data, navio, pier);
alter table public.navios_escala enable row level security;
drop policy if exists navios_escala_admin on public.navios_escala;
create policy navios_escala_admin on public.navios_escala for select using (public.e_admin());
revoke all on public.navios_escala from anon, authenticated;
grant select on public.navios_escala to authenticated;

-- escala de Búzios do PDF (só datas a partir de 24/12/2026; as passadas não importam mais)
insert into public.navios_escala (data, chegada, partida, navio, pier) values
('2026-12-24','08:00','18:00','MSC MUSICA','centro'),
('2026-12-27','10:00','19:00','MSC VIRTUOSA','centro'),
('2026-12-28','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2026-12-31','07:00','16:00','MSC MUSICA','centro'),
('2026-12-31','07:00','15:00','MSC DIVINA','porto_veleiro'),
('2027-01-02','08:00','18:00','BUENAVISTA','porto_veleiro'),
('2027-01-03','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-01-04','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-01-06','08:00','18:00','MSC MUSICA','centro'),
('2027-01-07','08:00','18:00','MSC DIVINA','porto_veleiro'),
('2027-01-09','08:00','19:00','MSC SPLENDIDA','centro'),
('2027-01-10','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-01-10','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-01-12','08:00','19:00','MSC DIVINA','porto_veleiro'),
('2027-01-13','08:00','18:00','MSC MUSICA','centro'),
('2027-01-16','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-01-17','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-01-18','08:00','19:00','MSC SPLENDIDA','centro'),
('2027-01-19','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-01-20','08:00','18:00','MSC MUSICA','centro'),
('2027-01-21','10:00','19:00','SEVEN SEAS MARINER','centro'),
('2027-01-22','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-01-23','08:00','23:59','EUROPA','centro'),
('2027-01-23','08:00','18:00','SEVEN SEAS MARINER','centro'),
('2027-01-24','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-01-25','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-01-27','08:00','19:00','MSC SPLENDIDA','centro'),
('2027-01-28','08:00','18:00','MSC MUSICA','centro'),
('2027-01-30','09:30','20:30','MSC DIVINA','porto_veleiro'),
('2027-01-31','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-02-02','10:00','20:00','MSC DIVINA','porto_veleiro'),
('2027-02-03','08:00','18:00','MSC MUSICA','porto_veleiro'),
('2027-02-05','08:00','19:00','MSC SPLENDIDA','centro'),
('2027-02-06','08:00','18:00','QUEEN ANNE','centro'),
('2027-02-06','13:00','20:00','AZAMARA JOURNEY','centro'),
('2027-02-07','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-02-08','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-02-10','08:00','18:00','MSC MUSICA','porto_veleiro'),
('2027-02-11','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-02-13','09:30','20:30','MSC DIVINA','porto_veleiro'),
('2027-02-14','08:00','18:00','BUENAVISTA','porto_veleiro'),
('2027-02-14','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-02-16','10:00','20:00','MSC DIVINA','porto_veleiro'),
('2027-02-17','08:00','18:00','MSC MUSICA','porto_veleiro'),
('2027-02-20','09:30','20:30','MSC DIVINA','porto_veleiro'),
('2027-02-21','08:00','18:00','BUENAVISTA','porto_veleiro'),
('2027-02-21','10:00','19:00','MSC VIRTUOSA','centro'),
('2027-02-23','09:00','19:00','MSC DIVINA','porto_veleiro'),
('2027-02-24','08:00','18:00','MSC MUSICA','porto_veleiro'),
('2027-02-27','06:00','18:00','MSC DIVINA','porto_veleiro'),
('2027-02-28','07:00','15:00','BUENAVISTA','porto_veleiro'),
('2027-02-28','09:00','19:00','MSC VIRTUOSA','centro'),
('2027-03-02','09:30','20:30','MSC DIVINA','porto_veleiro'),
('2027-03-03','08:00','18:00','MSC MUSICA','porto_veleiro'),
('2027-03-06','08:00','19:00','MSC DIVINA','porto_veleiro'),
('2027-03-07','07:00','15:00','BUENAVISTA','porto_veleiro'),
('2027-03-07','09:00','19:00','MSC VIRTUOSA','centro'),
('2027-03-09','09:30','20:30','MSC DIVINA','porto_veleiro'),
('2027-03-10','08:00','18:00','MSC MUSICA','porto_veleiro'),
('2027-03-13','07:00','16:00','MSC DIVINA','porto_veleiro'),
('2027-03-14','07:00','15:00','BUENAVISTA','porto_veleiro'),
('2027-03-14','09:00','19:00','MSC VIRTUOSA','centro'),
('2027-03-16','10:00','20:00','MSC MUSICA','porto_veleiro'),
('2027-03-17','08:00','18:00','INSIGNIA','centro'),
('2027-03-20','10:00','17:00','MSC MUSICA','porto_veleiro'),
('2027-03-21','07:00','15:00','BUENAVISTA','porto_veleiro'),
('2027-03-21','09:00','19:00','MSC VIRTUOSA','centro'),
('2027-03-23','10:00','20:00','MSC MUSICA','porto_veleiro'),
('2027-03-26','08:00','18:00','SCENIC ECLIPSE','centro'),
('2027-03-27','10:00','17:00','MSC MUSICA','porto_veleiro'),
('2027-03-28','07:00','15:00','BUENAVISTA','porto_veleiro'),
('2027-03-28','09:00','19:00','MSC VIRTUOSA','centro'),
('2027-03-31','08:00','17:00','MSC MUSICA','porto_veleiro'),
('2027-04-05','07:00','18:00','MSC VIRTUOSA','centro'),
('2027-04-07','08:00','18:00','SEABOURN VENTURE','centro') 
on conflict (data, navio, pier) do nothing;

-- de que píer com navio é este local de embarque (nulo = local que não recebe navio: Golfinho, marinas etc.)
create or replace function public._pier_navio(e text) returns text language sql immutable set search_path to 'public' as $f$
  select case when e ~* 'p[ií]er\s+do\s+centro' then 'centro' when e ~* 'porto\s+veleiro' then 'porto_veleiro' end
$f$;

-- reservas futuras de Búzios em píer com navio no mesmo dia (horário do passeio cruza chegada..partida; sem horário = dia todo,
-- exceto passeio "noite"). livre = onde dá para embarcar nesse dia (Golfinho sempre; o outro píer se não tiver navio nele).
create or replace function public._navio_conflitos()
returns table (bloqueio_id bigint, data date, lancha text, lancha_nome text, horario text, hora_ini text, hora_fim text,
               embarque text, pier text, cliente text, navio text, chegada time, partida time, livre text)
language sql stable security definer set search_path to 'public' as $f$
  with r as (
    select b.id, b.data, b.lancha, coalesce(l.nome, b.lancha) lancha_nome, b.horario, a.hora_ini::text hi, a.hora_fim::text hf,
           a.embarque, public._pier_navio(a.embarque) pier, a.cliente
      from public.bloqueios b
      join public.anotacoes a on a.bloqueio_id = b.id
      left join public.lanchas l on l.slug = b.lancha
     where b.data >= (now() at time zone 'America/Sao_Paulo')::date
       and coalesce(l.dados->>'cidade', 'buzios') = 'buzios'
  )
  select r.id, r.data, r.lancha, r.lancha_nome, r.horario, r.hi, r.hf, r.embarque, r.pier, r.cliente,
         n.navio, n.chegada, n.partida,
         case when exists (select 1 from public.navios_escala o where o.data = r.data
                            and o.pier = case r.pier when 'centro' then 'porto_veleiro' else 'centro' end)
              then 'Píer do Golfinho'
              else 'Píer do Golfinho ou ' || case r.pier when 'centro' then 'Porto Veleiro' else 'Píer do Centro' end end
    from r
    join public.navios_escala n on n.data = r.data and n.pier = r.pier
   where r.pier is not null
     and case
           when r.hi ~ '^\d{1,2}:\d{2}' and r.hf ~ '^\d{1,2}:\d{2}' then
             -- passeio que vira a meia-noite (Réveillon) termina depois de qualquer navio
             (r.hi::time < n.partida) and (r.hf::time > n.chegada or r.hf::time <= r.hi::time)
           else coalesce(r.horario, '') <> 'noite'
         end
$f$;
revoke all on function public._navio_conflitos() from public, anon, authenticated;
grant execute on function public._navio_conflitos() to service_role;

-- para o painel/consulta do administrador
drop function if exists public.navio_conflitos();
create function public.navio_conflitos()
returns table (bloqueio_id bigint, data date, lancha text, lancha_nome text, horario text, hora_ini text, hora_fim text,
               embarque text, pier text, cliente text, navio text, chegada time, partida time, livre text)
language sql stable security definer set search_path to 'public' as $f$
  select * from public._navio_conflitos() where public.e_admin() order by 2, 4
$f$;
revoke all on function public.navio_conflitos() from public, anon;
grant execute on function public.navio_conflitos() to authenticated, service_role;

create table if not exists public.avisos_navio (
  id bigint generated always as identity primary key,
  bloqueio_id bigint not null,
  data date not null,
  pier text not null,
  navio text not null,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz,
  tentativas int not null default 0,
  resultado jsonb
);
-- um aviso por reserva + dia + píer + navio: mudar a data para outro dia de navio avisa de novo
create unique index if not exists avisos_navio_um on public.avisos_navio (bloqueio_id, data, pier, navio);
create index if not exists avisos_navio_pend on public.avisos_navio (criado_em) where enviado_em is null;
alter table public.avisos_navio enable row level security;
drop policy if exists avisos_navio_admin on public.avisos_navio;
create policy avisos_navio_admin on public.avisos_navio for select using (public.e_admin());
revoke all on public.avisos_navio from anon, authenticated;
grant select on public.avisos_navio to authenticated;

-- as 12 reservas que já estavam em conflito em 24/12/2026 foram listadas ao Rodrigo na conversa: não repetir por push/e-mail
insert into public.avisos_navio (bloqueio_id, data, pier, navio, enviado_em, resultado)
select c.bloqueio_id, c.data, c.pier, c.navio, now(), '{"avisado_na_conversa":"2026-12-24"}'::jsonb
  from public._navio_conflitos() c
 where c.bloqueio_id in (714, 417, 50, 354, 478, 52, 705, 569, 53, 391, 549, 551)
on conflict do nothing;

create or replace function public.aviso_navio_chamar() returns void language plpgsql security definer set search_path = public as $$
begin
  perform net.http_post(url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/aviso-navio',
    headers := jsonb_build_object('content-type','application/json','x-chave',chave),
    body := '{"acao":"enviar"}'::jsonb, timeout_milliseconds := 30000)
  from public.resgate_config where id = 1 and chave is not null;
exception when others then null;
end $$;
revoke all on function public.aviso_navio_chamar() from public, anon, authenticated;

-- põe na fila os conflitos novos e chama a função se tiver algo para mandar
create or replace function public.avisos_navio_gerar() returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into public.avisos_navio (bloqueio_id, data, pier, navio)
  select c.bloqueio_id, c.data, c.pier, c.navio from public._navio_conflitos() c
  on conflict do nothing;
  get diagnostics n = row_count;
  if n > 0 or exists (select 1 from public.avisos_navio where enviado_em is null and tentativas < 5 and criado_em > now() - interval '2 days') then
    perform public.aviso_navio_chamar();
  end if;
  return n;
end $$;
revoke all on function public.avisos_navio_gerar() from public, anon, authenticated;
grant execute on function public.avisos_navio_gerar() to service_role;

do $$ begin
  perform cron.unschedule('aviso-navio') where exists (select 1 from cron.job where jobname = 'aviso-navio');
  perform cron.schedule('aviso-navio', '*/15 * * * *', $c$select public.avisos_navio_gerar()$c$);
end $$;

-- Conferir
select count(*) navios from public.navios_escala;
select count(*) conflitos, count(*) filter (where a.enviado_em is null) novos
  from public._navio_conflitos() c left join public.avisos_navio a using (bloqueio_id, data, pier, navio);
