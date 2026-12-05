-- publicar: auto
-- Referência de mercado conferida por foto (Rodrigo 05/12/2026: "analisar as fotos, não só o nome ou o tamanho").
-- lancha: slug da NOSSA lancha quando o anúncio é a mesma embarcação revendida por outra agência
--         (aparece só na própria lancha, como "mesma lancha", e não entra como concorrente de outra).
-- conferido_em: data em que as fotos do anúncio foram comparadas com as nossas.
-- ativo: false quando o anúncio não existe mais no site do concorrente (não entra na faixa nem na revisão diária).
-- Não mexe em preço nenhum nosso. Idempotente.

alter table public.referencia_mercado add column if not exists lancha text check (lancha is null or lancha ~ '^[a-z0-9-]{1,60}$');
alter table public.referencia_mercado add column if not exists conferido_em date;
alter table public.referencia_mercado add column if not exists ativo boolean not null default true;

-- mesma embarcação (fotos iguais às do nosso site)
update public.referencia_mercado set lancha='bubbles', conferido_em='2026-12-05', atualizado_em=now()
 where operador='Navegue Temporada' and descricao='Coral 26 Bubbles até 11 pessoas';
update public.referencia_mercado set lancha='bubbles', conferido_em='2026-12-05', fonte='https://vivalagostours.com/lancha-para-11-pessoas-em-buzios/', atualizado_em=now()
 where operador='Viva Lagos Tours' and descricao='26 pés com piscina inflável (Bubbles) até 11 pessoas';
update public.referencia_mercado set lancha='compostela', conferido_em='2026-12-05', atualizado_em=now()
 where operador='Navegue Temporada' and descricao='Focker 21.5 Compostela até 6 pessoas';
update public.referencia_mercado set lancha='gratidao', conferido_em='2026-12-05',
 obs='É a Gratidão (27,5 pés, casco azul, motor de popa), não a Gratidão XX. Fotos iguais às do nosso site',
 fonte='https://buziostriptour.com/lancha/lancha-de-27-pes-ate-10-pessoas/', atualizado_em=now()
 where operador='Búzios Trip Tour' and descricao='Lancha 27,5 pés até 10 pessoas';

insert into public.referencia_mercado (operador, descricao, pes, pessoas, preco4, preco7, a_partir_de, obs, fonte, visto_em, lancha, conferido_em) values
 ('Viva Lagos Tours','Lancha 35 pés até 16 pessoas (Miss Bardot)',35,16,3300,null,true,'É a Miss Bardot revendida (foto e arquivo com o nome dela)','https://vivalagostours.com/passeio-de-lancha-em-buzios/','2026-12-05','miss-bardot','2026-12-05')
on conflict (operador, descricao) do nothing;

-- concorrentes de verdade (outra embarcação), fotos conferidas
update public.referencia_mercado set conferido_em='2026-12-05', atualizado_em=now()
 where conferido_em is null and (operador, descricao) in (
  ('Navegue Temporada','Coral 24 Be Happy II até 8 pessoas'),
  ('Navegue Temporada','Focker 240 Open Hórus até 10 pessoas'),
  ('Navegue Temporada','Tecnoboat 26 Fun Sea até 7 pessoas'),
  ('Viva Lagos Tours','Coral 21 pés até 7 pessoas'),
  ('Viva Lagos Tours','CF 34 pés até 16 pessoas'),
  ('Viva Lagos Tours','Marzulo 41 pés até 24 pessoas'),
  ('Búzios Trip Tour','Lancha 26 pés até 9 pessoas'),
  ('Búzios Trip Tour','Lancha 26 pés até 11 pessoas'),
  ('Búzios Trip Tour','Lancha luxo 28 pés até 9 pessoas'));
update public.referencia_mercado set fonte='https://vivalagostours.com/passeio-de-lancha-em-buzios/', atualizado_em=now()
 where operador='Viva Lagos Tours' and fonte='https://vivalagostours.com/lanchas-em-buzios/';

-- anúncios que não aparecem mais no site do concorrente (05/12/2026)
update public.referencia_mercado set ativo=false, obs=left(coalesce(obs||'. ','')||'Não aparece mais no site em 05/12/2026',300), atualizado_em=now()
 where ativo and ((operador='Viva Lagos Tours' and descricao in ('Coral 24 pés até 8 pessoas','Nhoa 38 pés até 16 pessoas','Lancha 45 pés dois andares até 24 pessoas'))
   or operador='RL Trips');
