-- publicar: auto
-- Manutenção não cobre passeio (Rodrigo 26/12/2026): "dono de lancha que vai colocar lancha dele em manutenção, se tiver
-- alugada, vai dar erro, vai falar que ele não pode porque está alugada. Só se ele cancelar a reserva que ele consegue."
-- Antes o painel só perguntava "mesmo assim?" e o banco aceitava; a reserva ficava marcada com a lancha fora do site.
--
-- O banco recusa marcar (ou estender) manutenção num dia que tem passeio, pré-reserva ou bloqueio da lancha
-- (bloqueios sem revenda) ou pedido aprovado. Venha de onde vier: painel do dono, administrador ou recusa do dono.
-- Na edição, só os dias que a manutenção passa a cobrir são conferidos (período antigo continua como está).
-- Recusa do dono com motivo "manutenção" (_recusa_bloqueia): o erro já cai no bloqueio só do horário pedido, sem mudar nada lá.
-- Usa a mesma trava (advisory lock por lancha+dia) do a0_bloqueio_sem_choque, então passeio e manutenção marcados no mesmo
-- segundo não passam os dois. Idempotente.

create or replace function public._manut_sem_passeio()
returns trigger language plpgsql security definer set search_path to 'public' as $f$
declare d date; dias text;
begin
  if tg_op = 'UPDATE' and new.lancha is not distinct from old.lancha and new.de >= old.de and new.ate <= old.ate then
    return new; -- só encurtou (ou não mudou): nenhum dia novo coberto
  end if;
  -- dias novos, em ordem (mesma ordem de trava em todo lugar evita deadlock); período no máximo ~1 ano
  for d in select g::date from generate_series(new.de, new.ate, interval '1 day') g
            where tg_op = 'INSERT' or new.lancha is distinct from old.lancha or not (g::date between old.de and old.ate)
            order by 1 loop
    perform pg_advisory_xact_lock(hashtext('vaga:' || new.lancha || ':' || d::text));
  end loop;
  select string_agg(to_char(x.data, 'DD/MM/YYYY'), ', ' order by x.data) into dias from (
    select distinct b.data from public.bloqueios b
     where b.lancha = new.lancha and b.revenda is null and b.data between new.de and new.ate
    union
    select distinct p.data from public.pedidos p
     where p.lancha = new.lancha and p.status = 'aprovado' and p.data between new.de and new.ate
  ) x
  where tg_op = 'INSERT' or new.lancha is distinct from old.lancha or not (x.data between old.de and old.ate);
  if dias is not null then
    raise exception 'passeio_marcado: %', dias
      using errcode = 'P0001', hint = 'Cancele a reserva antes de colocar a lancha em manutenção.';
  end if;
  return new;
end $f$;

drop trigger if exists manut_sem_passeio on public.manutencoes;
create trigger manut_sem_passeio before insert or update of lancha, de, ate on public.manutencoes
  for each row execute function public._manut_sem_passeio();
revoke all on function public._manut_sem_passeio() from public, anon, authenticated;
