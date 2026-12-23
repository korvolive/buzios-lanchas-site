-- publicar: auto
-- Rodrigo 23/12: quarto jet ski do Joel (Jet ski 4) = "Passeio 4", Sea-Doo GTI (branco e verde-água). Fotos 16:10 pelo Claude. Continua OCULTO.
update public.jetskis set nome = 'Passeio 4', modelo = 'Sea-Doo GTI',
  fotos = array['https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-d3db1120-aa89-4c80-bcac-0fb7d1ba320d/2026-12-23_passeio4-gti-1.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-d3db1120-aa89-4c80-bcac-0fb7d1ba320d/2026-12-23_passeio4-gti-2.jpg','https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/jetski-d3db1120-aa89-4c80-bcac-0fb7d1ba320d/2026-12-23_passeio4-gti-3.jpg']
where id = 'd3db1120-aa89-4c80-bcac-0fb7d1ba320d' and nome = 'Jet ski 4';
