-- publicar: auto
-- 28/12/2026 (Rodrigo): novo local de embarque "Cais dos Pescadores (Praia da Armação)", o cais ao lado do Píer do
-- Golfinho, já na Praia da Armação (Av. José Bento Ribeiro Dantas, 296-408). Pin do Google confirmado pelo Rodrigo.
-- Não confundir: no Google o Píer do Golfinho aparece como "Porto dos Pescadores"; esse é outro.
-- A Seafari passa a embarcar sempre lá (4h e 7h). Reservas já feitas não mudam (ficam no local gravado nelas).
-- Variações do nome (Cais/Píer/Pier dos Pescadores, com ou sem "Praia da Armação") são gravadas com o nome único,
-- para o link do Maps sempre achar o pin. "Porto dos Pescadores" NÃO entra (é o Golfinho no Google). Idempotente.
create or replace function public._embarque_nome(t text) returns text
  language sql immutable set search_path to 'public'
as $f$
  select case
    when t ~* '^\s*br\s*marinas?(\s*[-,]?\s*(de\s+|em\s+)?b[uú]zios)?\s*$' then 'BR Marina'
    when t ~* '^\s*marin[ae]\s*(e\s+|&\s*)?canal(\s*[-,]?\s*(de\s+|em\s+)?b[uú]zios)?\s*$' then 'Marine Canal Búzios'
    when t ~* '^\s*(cais|p[ií]er)\s+dos\s+pescadores(\s*[-,(]?\s*(praia\s+da\s+)?arma[cç][aã]o\s*\)?)?\s*$' then 'Cais dos Pescadores (Praia da Armação)'
    else t end
$f$;

update public.lanchas
   set dados = jsonb_set(dados, '{embarque}',
         '{"4":["Cais dos Pescadores (Praia da Armação)"],"7":["Cais dos Pescadores (Praia da Armação)"]}'::jsonb)
 where slug = 'seafari'
   and dados->'embarque' is distinct from
       '{"4":["Cais dos Pescadores (Praia da Armação)"],"7":["Cais dos Pescadores (Praia da Armação)"]}'::jsonb;

-- Conferir
select slug, dados->'embarque' as embarque from public.lanchas where slug = 'seafari';
select public._embarque_nome('Píer dos Pescadores') a, public._embarque_nome('cais dos pescadores - praia da armação') b,
       public._embarque_nome('Porto dos Pescadores') c, public._embarque_nome('BR Marina') d;
