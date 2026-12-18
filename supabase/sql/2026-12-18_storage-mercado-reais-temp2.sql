-- publicar: auto
-- TEMPORÁRIO (Rodrigo 18/12, card "Sim, abre e fecha depois"): a VPS sobe as fotos reais dos produtos do Duo em lanchas/mercado-reais/.
-- A 1ª versão consultava papeis_painel direto (o papel authenticated não lê essa tabela). Agora usa papel_painel(), igual a "comprovantes: operador envia passeio".
-- Será removida em 2026-12-18_storage-mercado-reais-fecha.sql.
drop policy if exists "lanchas: equipe envia mercado-reais (temp)" on storage.objects;
create policy "lanchas: equipe envia mercado-reais (temp)" on storage.objects for insert to authenticated
  with check (bucket_id = 'lanchas' and (storage.foldername(name))[1] = 'mercado-reais'
              and (public.e_admin() or public.papel_painel() = 'operador'));
