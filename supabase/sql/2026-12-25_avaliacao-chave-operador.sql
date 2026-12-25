-- publicar: auto
-- Avaliação da lancha certa, parte da VPS (25/12/2026): o painel-worker da VPS entra como operador (sem service_role).
-- Estas funções deixam só o operador (ou admin) pegar a chave do link /avaliar-google/?r=&k=, saber se o cliente já
-- clicou/avaliou (para o lembrete ir só a quem não fez nada) e ler as avaliações novas (alerta de nota baixa). Idempotente.

create or replace function public.avaliacao_chave_operador(b bigint)
returns text language plpgsql security definer set search_path to 'public' as $$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  return public.avaliacao_chave(b);
end $$;
revoke all on function public.avaliacao_chave_operador(bigint) from public, anon;
grant execute on function public.avaliacao_chave_operador(bigint) to authenticated, service_role;

create or replace function public.avaliacao_estado_operador(b bigint)
returns table(clicou boolean, nota int)
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  return query select exists (select 1 from public.cliques_google c where c.bloqueio_id = b),
                      (select ap.nota from public.avaliacoes_passeio ap where ap.bloqueio_id = b);
end $$;
revoke all on function public.avaliacao_estado_operador(bigint) from public, anon;
grant execute on function public.avaliacao_estado_operador(bigint) to authenticated, service_role;

create or replace function public.avaliacoes_passeio_operador(desde timestamptz default now() - interval '2 days')
returns table(bloqueio_id bigint, lancha text, nota int, texto text, autor text, data_passeio date, criado_em timestamptz, atualizado_em timestamptz)
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  return query select ap.bloqueio_id, ap.lancha, ap.nota, ap.texto, ap.autor, ap.data_passeio, ap.criado_em, ap.atualizado_em
                 from public.avaliacoes_passeio ap where ap.atualizado_em >= desde order by ap.atualizado_em;
end $$;
revoke all on function public.avaliacoes_passeio_operador(timestamptz) from public, anon;
grant execute on function public.avaliacoes_passeio_operador(timestamptz) to authenticated, service_role;
