-- publicar: auto
-- Rodrigo 2026-12-28 (Vem Verão apareceu com "1 (1)" no card da home por uma nota 1 da Flavia, provável toque errado):
-- o site mostra só as avaliações de passeio com 5 estrelas (nota e comentário, como antes; a nota da lancha fica 5,0).
-- Notas de 1 a 4 continuam gravadas em avaliacoes_passeio, mas só o administrador vê (painel, RLS e_admin) e é avisado pela VPS.
-- Mesmo nome e mesmos argumentos: create or replace mantém as permissões (anon, authenticated, service_role). Idempotente.
create or replace function public.avaliacoes_passeio_site(l text default null)
returns table(lancha text, autor text, nota integer, texto text, data date)
language sql stable security definer set search_path = public as $$
  select ap.lancha, ap.autor, ap.nota, ap.texto, coalesce(ap.data_passeio, ap.criado_em::date)
    from public.avaliacoes_passeio ap
   where not ap.oculta and ap.nota = 5 and (l is null or ap.lancha = l)
   order by ap.criado_em desc limit 2000
$$;
revoke all on function public.avaliacoes_passeio_site(text) from public;
grant execute on function public.avaliacoes_passeio_site(text) to anon, authenticated, service_role;
