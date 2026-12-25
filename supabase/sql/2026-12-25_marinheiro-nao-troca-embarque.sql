-- publicar: auto
-- Rodrigo 24/12/2026: o marinheiro fixo não troca mais o local de embarque. Quem troca é o Rodrigo (painel);
-- se o marinheiro precisar, fala com ele. Motivo: Jhonatan (fixo da Miss Bardot) trocou o embarque da
-- reserva 27 (20/02/2027) de BR Marina para Marine Canal Búzios por engano e gerou aviso estranho.
-- A função fica só recusando (app antigo aberto em algum celular recebe erro em vez de gravar)
-- e ninguém mais tem permissão de chamar.
create or replace function public.embarque_marinheiro(bid bigint, local text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  raise exception 'Só a Búzios Lanchas troca o local de embarque. Fale com a gente.';
end $function$;

revoke all on function public.embarque_marinheiro(bigint, text) from public, anon, authenticated;
