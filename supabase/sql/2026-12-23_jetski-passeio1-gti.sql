-- publicar: auto
-- Rodrigo 23/12: segundo jet ski do Joel (Jet ski 2) = "Passeio 1", Sea-Doo GTI SE (roxo). Fotos enquadradas 16:10 pelo Claude
-- (sobem pelo workflow fotos-storage). Continua OCULTO: o Rodrigo liga no painel.
update public.jetskis set nome = 'Passeio 1', modelo = 'Sea-Doo GTI SE',
  fotos = array['https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio1-gti-1.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio1-gti-2.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio1-gti-3.jpg']
where id = '5c19c1cc-0f3f-43f8-b41e-e09127f37a63' and nome = 'Jet ski 2';
