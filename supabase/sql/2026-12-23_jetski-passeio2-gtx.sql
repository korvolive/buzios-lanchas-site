-- publicar: auto
-- Rodrigo 23/12: primeiro jet ski do Joel (Jet ski 1) = "Passeio 2", Sea-Doo GTX Pro. Fotos enquadradas 16:10 pelo Claude
-- (sobem pelo workflow fotos-storage). Continua OCULTO: o Rodrigo liga no painel.
update public.jetskis set nome = 'Passeio 2', modelo = 'Sea-Doo GTX Pro',
  fotos = array['https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio2-gtx-1.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio2-gtx-2.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio2-gtx-3.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio2-gtx-4.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio2-gtx-5.jpg']
where id = '618cc918-e462-494b-9b2d-42b9427328ae' and nome = 'Jet ski 1';
