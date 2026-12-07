-- publicar: auto
-- Rodrigo 2026-12-07: o botão "Não vou poder ir" do app é só para marinheiro contratado ou freelancer.
-- Dono que pilota a própria lancha (marinheiro fixo dela) não pode sair do passeio pelo app: se não puder ir,
-- resolve direto com o Rodrigo. O app já esconde o botão; aqui o banco recusa também ('dono').
-- Idempotente.
create or replace function public.recusar_passeio(bid bigint)
 returns text
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare nm text;
begin
  if exists (select 1 from public.donos d join public.bloqueios b on b.lancha = d.lancha
             where b.id = bid and d.user_id = auth.uid()) then
    return 'dono';
  end if;
  select coalesce((select m.nome from public.marinheiros m join public.bloqueios b on b.lancha = m.lancha where b.id = bid and m.user_id = auth.uid()),
                  (select f.nome from public.freelancers f where f.user_id = auth.uid()), 'Marinheiro') into nm;
  update public.anotacoes a set marinheiro = null, marinheiro_recusou = nm from public.bloqueios b
   where a.bloqueio_id = bid and b.id = bid and a.marinheiro = auth.uid() and b.data >= current_date;
  if not found then return 'nao_encontrado'; end if;
  return 'ok';
end $function$;
