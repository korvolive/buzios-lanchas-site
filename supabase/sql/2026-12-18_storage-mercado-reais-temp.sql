-- publicar: auto
-- TEMPORÁRIO (Rodrigo 18/12, card "Sim, abre e fecha depois"): a equipe do painel (operador/admin) envia as fotos reais dos produtos do mercado só na pasta lanchas/mercado-reais/.
-- Removida logo depois do envio por 2026-12-18_storage-mercado-reais-fecha.sql. Idempotente.
drop policy if exists "lanchas: equipe envia mercado-reais (temp)" on storage.objects;
create policy "lanchas: equipe envia mercado-reais (temp)" on storage.objects for insert to authenticated
  with check (bucket_id = 'lanchas' and (storage.foldername(name))[1] = 'mercado-reais'
              and (public.e_admin() or exists (select 1 from public.papeis_painel pp where pp.user_id = auth.uid())));
