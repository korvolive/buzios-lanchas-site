-- publicar: auto
-- Rodrigo 2026-12-31: todo passeio NOVO fechado na Miss Bardot já sai com o Caíque (Kaique) escalado
-- como ajudante. Se precisar mudar, o Rodrigo (ou o marinheiro fixo) troca no painel, e a troca fica:
-- o banco não põe o Caíque de volta no mesmo passeio.
-- "Fechado" = passeio com nome do cliente que não é pré-reserva (pré-reserva = valor lançado e sinal zero).
-- Vale na hora em que o passeio é lançado já fechado ou quando a pré-reserva vira passeio (sinal pago).
-- Passeios que já estavam fechados antes de hoje não mudam. Idempotente.

-- ajudante padrão por lancha (só o servidor/funções lêem)
create table if not exists public.ajudante_padrao (
  lancha text primary key,
  user_id uuid not null,
  desde timestamptz not null default now()
);
alter table public.ajudante_padrao enable row level security;
revoke all on public.ajudante_padrao from public, anon, authenticated;

-- passeios em que o ajudante padrão já foi posto uma vez (não repõe depois de alguém tirar ou trocar)
create table if not exists public.ajudante_auto_feito (
  bloqueio_id bigint primary key,
  user_id uuid,
  em timestamptz not null default now()
);
alter table public.ajudante_auto_feito enable row level security;
revoke all on public.ajudante_auto_feito from public, anon, authenticated;

-- Caíque na Miss Bardot (precisa estar cadastrado como ajudante dela)
insert into public.ajudante_padrao (lancha, user_id)
select a.lancha, a.user_id from public.ajudantes a
 where a.lancha = 'miss-bardot' and a.user_id = '0b2f90d4-afaa-4b39-ad15-dcd6c9b9349f'
on conflict (lancha) do update set user_id = excluded.user_id;

create or replace function public.tg_ajudante_padrao() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare bl record; aj uuid;
  fech_new boolean; fech_old boolean;
begin
  if new.ajudante_id is not null or new.bloqueio_id is null then return new; end if;
  fech_new := coalesce(btrim(new.cliente), '') <> ''
    and not (coalesce(new.valor, 0) > 0 and new.sinal is not null and new.sinal = 0);
  if not fech_new then return new; end if;
  if tg_op = 'UPDATE' then
    fech_old := coalesce(btrim(old.cliente), '') <> ''
      and not (coalesce(old.valor, 0) > 0 and old.sinal is not null and old.sinal = 0);
    if fech_old then return new; end if; -- já era fechado: não mexe (inclui passeios antigos)
  elsif exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then
    return new; -- upsert de passeio que já existe
  end if;
  if exists (select 1 from public.ajudante_auto_feito f where f.bloqueio_id = new.bloqueio_id) then return new; end if;
  select * into bl from public.bloqueios where id = new.bloqueio_id;
  if bl.id is null or bl.data < (now() at time zone 'America/Sao_Paulo')::date then return new; end if;
  select p.user_id into aj from public.ajudante_padrao p
    join public.ajudantes a on a.user_id = p.user_id and a.lancha = p.lancha
   where p.lancha = bl.lancha;
  if aj is null then return new; end if;
  -- já está em outro passeio nesse horário: não marca (sem erro)
  if exists (select 1 from public.anotacoes a join public.bloqueios b on b.id = a.bloqueio_id
              where a.ajudante_id = aj and b.id <> bl.id and b.data = bl.data
                and public.choca_horario(b.horario, bl.horario)) then
    return new;
  end if;
  insert into public.ajudante_auto_feito (bloqueio_id, user_id) values (bl.id, aj) on conflict do nothing;
  new.ajudante_id := aj;
  -- avisa o confere_ajudante (roda logo depois) que esta escala é automática, não de quem está logado
  perform set_config('buzios.ajudante_auto', bl.id::text, true);
  return new;
end $$;
revoke all on function public.tg_ajudante_padrao() from public, anon, authenticated;

-- ordem alfabética: depois do a_00_pre_reserva_sinal_zero (que marca a pré-reserva) e antes do confere_ajudante (que preenche o nome)
drop trigger if exists b_ajudante_padrao on public.anotacoes;
create trigger b_ajudante_padrao before insert or update on public.anotacoes
  for each row execute function public.tg_ajudante_padrao();

-- confere_ajudante: a escala automática passa mesmo quando quem dispara é o cliente/servidor
create or replace function public.confere_ajudante() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare l text; nm text; auto boolean;
begin
  if tg_op = 'UPDATE' and new.ajudante_id is not distinct from old.ajudante_id then return new; end if;
  if tg_op = 'INSERT' and new.ajudante_id is null then return new; end if;
  auto := new.ajudante_id is not null
    and coalesce(current_setting('buzios.ajudante_auto', true), '') = new.bloqueio_id::text
    and exists (select 1 from public.ajudante_auto_feito f where f.bloqueio_id = new.bloqueio_id and f.user_id = new.ajudante_id);
  if not auto and auth.uid() is not null and not public.pode_escalar_ajudante(new.bloqueio_id) then raise exception 'Só a Búzios Lanchas ou o marinheiro fixo escalam ajudantes'; end if;
  if new.ajudante_id is null then return new; end if;
  select b.lancha into l from public.bloqueios b where b.id = new.bloqueio_id;
  select coalesce(nullif(a.nome,''), p.nome) into nm from public.ajudantes a left join public.perfis p on p.user_id = a.user_id
   where a.user_id = new.ajudante_id and a.lancha = l;
  if not found then raise exception 'Esse ajudante não está cadastrado nesta lancha'; end if;
  if nm is not null then new.ajudante := left(nm, 60); end if;
  return new;
end $$;
