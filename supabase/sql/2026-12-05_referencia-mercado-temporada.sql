-- publicar: auto
-- Preços de temporada dos concorrentes (Rodrigo 05/12/2026: "tem que ver preço de temporada: baixa, alta, Réveillon").
-- Só o que o próprio site do concorrente publica, visto em 05/12/2026. Búzios Trip Tour diz "feriados, Réveillon e Carnaval sob consulta".
-- preco4_alta/preco7_alta + periodo_alta: preço do período alto que o anúncio publica (ex.: 24/12 ao Carnaval).
-- preco4_reveillon/preco7_reveillon: quando o anúncio tem preço próprio de Ano-Novo. Não mexe em preço nosso. Idempotente.

alter table public.referencia_mercado add column if not exists preco4_alta int check (preco4_alta is null or preco4_alta between 100 and 100000);
alter table public.referencia_mercado add column if not exists preco7_alta int check (preco7_alta is null or preco7_alta between 100 and 100000);
alter table public.referencia_mercado add column if not exists periodo_alta text check (periodo_alta is null or length(periodo_alta) <= 60);
alter table public.referencia_mercado add column if not exists preco4_reveillon int check (preco4_reveillon is null or preco4_reveillon between 100 and 100000);
alter table public.referencia_mercado add column if not exists preco7_reveillon int check (preco7_reveillon is null or preco7_reveillon between 100 and 100000);

-- Viva Lagos (páginas de cada lancha)
update public.referencia_mercado set preco4=1500, preco7=2500, preco4_alta=2000, preco7_alta=3000, periodo_alta='24/12 ao Carnaval',
 fonte='https://vivalagostours.com/lancha-coral-21pes-para-ate-7-pessoas/', visto_em='2026-12-05', atualizado_em=now()
 where operador='Viva Lagos Tours' and descricao='Coral 21 pés até 7 pessoas';
update public.referencia_mercado set preco4=2300, preco7=3500, preco4_alta=2500, preco7_alta=4000, periodo_alta='24/12 a 09/01', visto_em='2026-12-05', atualizado_em=now()
 where operador='Viva Lagos Tours' and descricao='26 pés com piscina inflável (Bubbles) até 11 pessoas';
update public.referencia_mercado set preco4=1800, preco7=2700, preco4_alta=1900, preco7_alta=2800, periodo_alta='25/12 ao Carnaval',
 obs='Até 9 pessoas. De 10 a 16: 2.000 / 3.000 (alta 2.100 / 3.100)',
 fonte='https://vivalagostours.com/aluguel-de-lancha-cf-34-pes-em-buzios-ate-16-pessoas/', visto_em='2026-12-05', atualizado_em=now()
 where operador='Viva Lagos Tours' and descricao='CF 34 pés até 16 pessoas';
update public.referencia_mercado set preco4=3300, preco7=4300, preco4_alta=5000, preco7_alta=7500, periodo_alta='27/12 a 10/01',
 preco4_reveillon=5000, preco7_reveillon=7500,
 fonte='https://vivalagostours.com/lancha-com-piscina-inflavel-em-buzios/', visto_em='2026-12-05', atualizado_em=now()
 where operador='Viva Lagos Tours' and descricao='Lancha 35 pés até 16 pessoas (Miss Bardot)';
update public.referencia_mercado set preco4=2900, preco7=3900, preco4_alta=2900, preco7_alta=4900, periodo_alta='Feriados e 24/12 ao Carnaval',
 fonte='https://vivalagostours.com/lancha-para-24-pessoas-em-buzios/', visto_em='2026-12-05', atualizado_em=now()
 where operador='Viva Lagos Tours' and descricao='Marzulo 41 pés até 24 pessoas';

-- Navegue Temporada
update public.referencia_mercado set preco4=2250, preco7=4300, preco4_alta=2500, periodo_alta='Alta temporada',
 obs='Mesma lancha do nosso site', visto_em='2026-12-05', atualizado_em=now()
 where operador='Navegue Temporada' and descricao='Coral 26 Bubbles até 11 pessoas';
update public.referencia_mercado set pessoas=11, preco4=3250, preco7=null, preco4_reveillon=4500,
 obs='Manhã. 6h por 3.750. Natal 3.750, Ano-Novo 4.500, Carnaval 4.400', visto_em='2026-12-05', atualizado_em=now()
 where operador='Navegue Temporada' and descricao='Coral 32 Santhiago';

-- Búzios Trip Tour: 7h que faltava (feriados e Réveillon sob consulta)
update public.referencia_mercado set preco7=2300, visto_em='2026-12-05', atualizado_em=now()
 where operador='Búzios Trip Tour' and descricao='Lancha 26 pés até 9 pessoas' and preco7 is null;
