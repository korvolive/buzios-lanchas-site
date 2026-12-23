-- publicar: auto
-- Rodrigo 23/12: terceiro jet ski do Joel (Jet ski 3) = "Passeio 3", Sea-Doo GTI SE (roxo e azul claro). Fotos 16:10 pelo Claude. Continua OCULTO.
update public.jetskis set nome = 'Passeio 3', modelo = 'Sea-Doo GTI SE',
  fotos = array['https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-7377751e-3815-4f8e-af90-b4ccbbad2a3d/2026-12-23_passeio3-gti-1.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-7377751e-3815-4f8e-af90-b4ccbbad2a3d/2026-12-23_passeio3-gti-2.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-7377751e-3815-4f8e-af90-b4ccbbad2a3d/2026-12-23_passeio3-gti-3.jpg']
where id = '7377751e-3815-4f8e-af90-b4ccbbad2a3d' and nome = 'Jet ski 3';
