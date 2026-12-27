-- publicar: auto
-- Nota da lancha pelo próprio WhatsApp (27/12/2026): depois do elogio, o cliente escolhe as estrelas numa lista do WhatsApp
-- e o painel-worker da VPS (papel operador) grava aqui, na lancha do passeio. Mesma regra da página: passeio realizado,
-- até 60 dias, uma nota por passeio (pode corrigir). O autor é montado no servidor. Idempotente.
create or replace function public.avaliar_passeio_operador(b bigint, nota int, texto text default null)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare k text;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  k := public.avaliacao_chave(b);
  if k is null then return false; end if;
  return public.avaliar_passeio(b, k, nota, texto);
end $$;
revoke all on function public.avaliar_passeio_operador(bigint, int, text) from public, anon;
grant execute on function public.avaliar_passeio_operador(bigint, int, text) to authenticated, service_role;
