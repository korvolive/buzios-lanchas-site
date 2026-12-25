-- publicar: auto
-- Rodrigo 25/12: colocar o jet ski em prática agora. Liga no site os 4 jet skis da Búzios Jet Ski
-- (Passeio 1 GTI, Passeio 2 GTX, Passeio 3 GTI, Passeio 4 GTI). Idempotente.
update public.jetskis set oculto = false
 where id in ('618cc918-e462-494b-9b2d-42b9427328ae','5c19c1cc-0f3f-43f8-b41e-e09127f37a63',
              '7377751e-3815-4f8e-af90-b4ccbbad2a3d','d3db1120-aa89-4c80-bcac-0fb7d1ba320d')
   and oculto;
