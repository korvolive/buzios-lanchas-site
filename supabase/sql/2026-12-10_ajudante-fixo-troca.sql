-- publicar: auto
-- Rodrigo 2026-12-10: o marinheiro fixo da lancha também pode trocar o ajudante do passeio
-- (antes só o administrador). E o Júnior (Junio de Souza Quintanilha, marinheiro freelancer)
-- vira opção de ajudante na Miss Bardot, junto com o Caíque e o Miguel. Idempotente.

-- quem pode escalar ajudante num passeio: administrador ou marinheiro fixo daquela lancha
create or replace function public.pode_escalar_ajudante(bid bigint) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select public.e_admin() or exists (
    select 1 from public.bloqueios b join public.marinheiros m on m.lancha = b.lancha and m.user_id = auth.uid() and m.fixo
     where b.id = bid);
$$;
revoke all on function public.pode_escalar_ajudante(bigint) from public, anon;
grant execute on function public.pode_escalar_ajudante(bigint) to authenticated;

create or replace function public.confere_ajudante() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare l text; nm text;
begin
  if tg_op = 'UPDATE' and new.ajudante_id is not distinct from old.ajudante_id then return new; end if;
  if tg_op = 'INSERT' and new.ajudante_id is null then return new; end if;
  if auth.uid() is not null and not public.pode_escalar_ajudante(new.bloqueio_id) then raise exception 'Só a Búzios Lanchas ou o marinheiro fixo escalam ajudantes'; end if;
  if new.ajudante_id is null then return new; end if;
  select b.lancha into l from public.bloqueios b where b.id = new.bloqueio_id;
  select coalesce(nullif(a.nome,''), p.nome) into nm from public.ajudantes a left join public.perfis p on p.user_id = a.user_id
   where a.user_id = new.ajudante_id and a.lancha = l;
  if not found then raise exception 'Esse ajudante não está cadastrado nesta lancha'; end if;
  if nm is not null then new.ajudante := left(nm, 60); end if;
  return new;
end $$;

-- ajudantes de uma lancha (administrador ou marinheiro fixo dela)
create or replace function public.ajudantes_da_lancha(l text) returns table(user_id uuid, nome text)
language sql stable security definer set search_path to 'public' as $$
  select a.user_id, coalesce(nullif(a.nome,''), p.nome)
    from public.ajudantes a left join public.perfis p on p.user_id = a.user_id
   where a.lancha = l and (public.e_admin() or exists (select 1 from public.marinheiros m where m.lancha = l and m.user_id = auth.uid() and m.fixo))
   order by 2;
$$;
revoke all on function public.ajudantes_da_lancha(text) from public, anon;
grant execute on function public.ajudantes_da_lancha(text) to authenticated;

-- ajudante atual de cada passeio futuro das lanchas em que sou marinheiro fixo
create or replace function public.ajudante_dos_passeios_fixo() returns table(bloqueio_id bigint, ajudante_id uuid, ajudante text)
language sql stable security definer set search_path to 'public' as $$
  select b.id, a.ajudante_id, a.ajudante
    from public.bloqueios b
    join public.marinheiros m on m.lancha = b.lancha and m.user_id = auth.uid() and m.fixo
    join public.anotacoes a on a.bloqueio_id = b.id
   where b.data >= current_date
   limit 300;
$$;
revoke all on function public.ajudante_dos_passeios_fixo() from public, anon;
grant execute on function public.ajudante_dos_passeios_fixo() to authenticated;

-- trocar (ou tirar, aj = null) o ajudante de um passeio
create or replace function public.trocar_ajudante(bid bigint, aj uuid) returns text
language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.pode_escalar_ajudante(bid) then raise exception 'Só a Búzios Lanchas ou o marinheiro fixo escalam ajudantes'; end if;
  if not exists (select 1 from public.anotacoes where bloqueio_id = bid) then raise exception 'passeio sem dados'; end if;
  update public.anotacoes set ajudante_id = aj, ajudante = case when aj is null then null else ajudante end where bloqueio_id = bid;
  return 'ok';
end $$;
revoke all on function public.trocar_ajudante(bigint, uuid) from public, anon;
grant execute on function public.trocar_ajudante(bigint, uuid) to authenticated;

-- Júnior como ajudante da Miss Bardot
insert into public.ajudantes (user_id, lancha, nome)
select u.id, 'miss-bardot', 'Junio de Souza Quintanilha' from auth.users u
 where lower(u.email) = 'junioquintanilhabz@gmail.com'
on conflict (user_id, lancha) do nothing;
