-- publicar: auto
-- 17/12/2026 (Rodrigo): a Les Zuzu saiu da BR Marina e agora fica na Marine Canal Búzios (Av. das Angélicas, 130,
-- bairro Marina, Búzios; pin do Google enviado pelo Rodrigo). No cadastro da lancha, o passeio de dia inteiro passa a
-- oferecer "Porto Veleiro (Praia dos Ossos)" ou "Marine Canal Búzios" no lugar da BR Marina. A marina nova também entra
-- como opção de embarque no painel (código). Reservas já feitas não mudam: o dono fala com o cliente.
-- Qualquer variação do nome (Marina e Canal, Marine Canal, Marina Canal Búzios...) é gravada como "Marine Canal Búzios",
-- igual ao que já acontece com a BR Marina, para o link do Maps sempre achar o pin. Idempotente.
create or replace function public._embarque_nome(t text) returns text
  language sql immutable set search_path to 'public'
as $f$
  select case
    when t ~* '^\s*br\s*marinas?(\s*[-,]?\s*(de\s+|em\s+)?b[uú]zios)?\s*$' then 'BR Marina'
    when t ~* '^\s*marin[ae]\s*(e\s+|&\s*)?canal(\s*[-,]?\s*(de\s+|em\s+)?b[uú]zios)?\s*$' then 'Marine Canal Búzios'
    else t end
$f$;

update public.lanchas
   set dados = jsonb_set(dados, '{embarque,7}',
         (select coalesce(jsonb_agg(case when e = 'BR Marina' then 'Marine Canal Búzios' else e end), '[]'::jsonb)
            from jsonb_array_elements_text(dados->'embarque'->'7') e))
 where slug = 'les-zuzu'
   and dados->'embarque'->'7' @> '["BR Marina"]'::jsonb;

-- Conferir
select slug, dados->'embarque' as embarque from public.lanchas where slug = 'les-zuzu';
select public._embarque_nome('Marina e Canal') a, public._embarque_nome('marine canal búzios') b, public._embarque_nome('BR Marinas Búzios') c;
