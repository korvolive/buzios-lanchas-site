-- publicar: auto
-- Rodrigo 2026-12-06 (cliente "Mov", Angra dos Reis): a mensagem pronta do Bordazul
-- "Olá! Quero ser avisado quando o Bordazul abrir em <cidade>." (e as versões EN/ES) é inscrição
-- na lista de espera de uma cidade que ainda não opera, não pedido de passeio.
-- O vigia chama lista_espera_registrar(): grava o contato na lista da cidade e devolve a resposta
-- curta pronta, dizendo em que cidades já operamos (lista vinda das lanchas visíveis, não fixa no texto)
-- e que avisaremos quando abrir lá. Sem perguntar dados.
-- Idempotente: create if not exists / create or replace / on conflict.

create table if not exists public.cidades (
  slug text primary key,
  nome text not null,
  uf text,
  apelidos text[] not null default '{}',
  ordem int not null default 100
);
alter table public.cidades enable row level security;
drop policy if exists cidades_ler on public.cidades;
create policy cidades_ler on public.cidades for select to anon, authenticated using (true);
grant select on public.cidades to anon, authenticated;

-- mesmos destinos de scripts/bordazul-gerar.py (DEST)
insert into public.cidades (slug, nome, uf, apelidos, ordem) values
  ('buzios', 'Búzios', 'RJ', '{"armacao dos buzios"}', 1),
  ('arraial', 'Arraial do Cabo', 'RJ', '{"arraial"}', 2),
  ('cabo-frio', 'Cabo Frio', 'RJ', '{}', 3),
  ('rio', 'Rio de Janeiro', 'RJ', '{"rio"}', 4),
  ('angra', 'Angra dos Reis', 'RJ', '{"angra"}', 5),
  ('paraty', 'Paraty', 'RJ', '{"parati"}', 6),
  ('ilhabela', 'Ilhabela', 'SP', '{}', 10),
  ('ubatuba', 'Ubatuba', 'SP', '{}', 11),
  ('guaruja', 'Guarujá', 'SP', '{}', 12),
  ('floripa', 'Florianópolis', 'SC', '{"floripa"}', 20),
  ('bombinhas', 'Bombinhas', 'SC', '{}', 21),
  ('camboriu', 'Balneário Camboriú', 'SC', '{"camboriu"}', 22),
  ('salvador', 'Salvador', 'BA', '{}', 30),
  ('morro', 'Morro de São Paulo', 'BA', '{}', 31),
  ('porto-seguro', 'Porto Seguro', 'BA', '{}', 32),
  ('maragogi', 'Maragogi', 'AL', '{}', 40),
  ('porto-galinhas', 'Porto de Galinhas', 'PE', '{}', 41),
  ('noronha', 'Fernando de Noronha', 'PE', '{"noronha"}', 42),
  ('capitolio', 'Capitólio', 'MG', '{}', 50),
  ('paranoa', 'Lago Paranoá, Brasília', 'DF', '{"brasilia","lago paranoa"}', 51),
  ('manaus', 'Rio Negro, Manaus', 'AM', '{"manaus","rio negro"}', 52)
on conflict (slug) do update set nome = excluded.nome, uf = excluded.uf, apelidos = excluded.apelidos, ordem = excluded.ordem;

create table if not exists public.lista_espera (
  id bigserial primary key,
  telefone text not null,
  nome text,
  cidade text not null references public.cidades(slug),
  idioma text not null default 'pt',
  marca text not null default 'bordazul',
  mensagem text,
  vezes int not null default 1,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  avisado_em timestamptz,
  unique (telefone, cidade)
);
alter table public.lista_espera enable row level security;
drop policy if exists lista_espera_admin on public.lista_espera;
create policy lista_espera_admin on public.lista_espera for select to authenticated using (public.e_admin());
revoke all on public.lista_espera from anon;
grant select on public.lista_espera to authenticated;

-- texto sem acento, minúsculo, espaços simples (não temos a extensão unaccent)
create or replace function public._sem_acento(t text) returns text
language sql immutable as $f$
  select btrim(regexp_replace(lower(translate(coalesce(t, ''),
    'ÁÀÂÃÄáàâãäÉÈÊËéèêëÍÌÎÏíìîïÓÒÔÕÖóòôõöÚÙÛÜúùûüÇçÑñ',
    'AAAAAaaaaaEEEEeeeeIIIIiiiiOOOOOoooooUUUUuuuuCcNn')), '\s+', ' ', 'g'))
$f$;

-- cidades onde já operamos = cidades com pelo menos uma lancha visível no site
create or replace function public.cidades_ativas()
returns table (slug text, nome text)
language sql stable security definer set search_path to 'public' as $f$
  select c.slug, c.nome from cidades c
  where exists (select 1 from lanchas l
                where coalesce(l.oculta, false) = false
                  and coalesce(nullif(l.dados->>'cidade', ''), 'buzios') = c.slug)
  order by c.ordem, c.nome
$f$;

-- "Búzios" / "Búzios e Cabo Frio" / "Búzios, Arraial do Cabo e Cabo Frio" (e = and / y)
create or replace function public._juntar_nomes(nomes text[], conj text) returns text
language sql immutable as $f$
  select case coalesce(array_length(nomes, 1), 0)
    when 0 then '' when 1 then nomes[1]
    else array_to_string(nomes[1:array_length(nomes, 1) - 1], ', ') || ' ' || conj || ' ' || nomes[array_length(nomes, 1)] end
$f$;

-- Reconhece a mensagem pronta (PT/EN/ES) e devolve idioma + cidade citada; null se não for.
create or replace function public.lista_espera_ler(p_texto text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $f$
declare
  t text := public._sem_acento(p_texto);
  idi text; trecho text; c record;
begin
  if t !~ 'bordazul' then return null; end if;
  trecho := substring(t from 'bordazul abrir em (.+)$');
  if trecho is not null then idi := 'pt'; end if;
  if trecho is null then trecho := substring(t from 'bordazul opens in (.+)$'); if trecho is not null then idi := 'en'; end if; end if;
  if trecho is null then trecho := substring(t from 'bordazul abra en (.+)$'); if trecho is not null then idi := 'es'; end if; end if;
  if trecho is null then return null; end if;
  trecho := btrim(regexp_replace(trecho, '[.!?,;:]+.*$', ''));
  select * into c from cidades x
   where trecho = public._sem_acento(x.nome) or trecho = any(x.apelidos)
      or trecho like public._sem_acento(x.nome) || '%'
   order by length(x.nome) desc limit 1;
  if not found then
    return jsonb_build_object('idioma', idi, 'cidade', null, 'texto_cidade', left(trecho, 60));
  end if;
  return jsonb_build_object('idioma', idi, 'cidade', c.slug, 'cidade_nome', c.nome);
end $f$;

-- Chamado pelo vigia (servidor). Grava/atualiza a inscrição e devolve a resposta pronta.
-- Retorno: {reconhecida:false} | {reconhecida:true, ativa:true, ...} (cidade já opera: segue o atendimento normal)
--          | {reconhecida:true, ativa:false, cidade, cidade_nome, idioma, novo, resposta}
create or replace function public.lista_espera_registrar(p_tel text, p_nome text, p_texto text, p_marca text default 'bordazul')
returns jsonb language plpgsql security definer set search_path to 'public' as $f$
declare
  r jsonb := public.lista_espera_ler(p_texto);
  idi text; v_slug text; nome_c text; ativas text[]; ativa boolean; novo boolean;
  tel text := regexp_replace(coalesce(p_tel, ''), '[^0-9]', '', 'g');
  pn text := nullif(btrim(split_part(coalesce(p_nome, ''), ' ', 1)), '');
  oi text; txt text;
begin
  if r is null then return jsonb_build_object('reconhecida', false); end if;
  if length(tel) < 10 or length(tel) > 15 then raise exception 'telefone invalido'; end if;
  idi := r->>'idioma'; v_slug := r->>'cidade'; nome_c := coalesce(r->>'cidade_nome', initcap(r->>'texto_cidade'));
  select array_agg(a.nome order by a.slug = 'buzios' desc) into ativas from public.cidades_ativas() a;
  ativa := v_slug is not null and exists (select 1 from public.cidades_ativas() a where a.slug = v_slug);
  if ativa then
    return jsonb_build_object('reconhecida', true, 'ativa', true, 'cidade', v_slug, 'cidade_nome', nome_c, 'idioma', idi);
  end if;
  if v_slug is null then
    -- cidade fora da lista do site: cria o registro para não perder a inscrição
    v_slug := left(regexp_replace(public._sem_acento(nome_c), '[^a-z0-9]+', '-', 'g'), 40);
    insert into cidades (slug, nome) values (v_slug, left(nome_c, 60)) on conflict (slug) do nothing;
  end if;
  insert into lista_espera (telefone, nome, cidade, idioma, marca, mensagem)
  values ('+' || tel, left(p_nome, 80), v_slug, idi, coalesce(p_marca, 'bordazul'), left(p_texto, 300))
  on conflict (telefone, cidade) do update
    set vezes = lista_espera.vezes + 1, atualizado_em = now(), idioma = excluded.idioma,
        nome = coalesce(excluded.nome, lista_espera.nome)
  returning (xmax = 0) into novo;
  -- nome do WhatsApp só entra se parecer nome de gente (letras, 2 a 20)
  if pn is not null and pn !~ '^[[:alpha:]]{2,20}$' then pn := null; end if;
  if idi = 'en' then
    oi := 'Hi' || coalesce(', ' || pn, '') || '! Thanks for your interest.';
    txt := oi || ' For now Bordazul only operates in ' || public._juntar_nomes(ativas, 'and') || ', not in ' || nome_c || ' yet. '
        || 'I have saved your contact and will let you know here as soon as we open in ' || nome_c || '. '
        || 'If you want a boat trip in ' || public._juntar_nomes(ativas, 'or') || ' in the meantime, just message me.';
  elsif idi = 'es' then
    oi := '¡Hola' || coalesce(', ' || pn, '') || '! Gracias por tu interés.';
    txt := oi || ' Por ahora Bordazul solo opera en ' || public._juntar_nomes(ativas, 'y') || ', todavía no en ' || nome_c || '. '
        || 'Ya guardé tu contacto y te aviso por aquí apenas abramos en ' || nome_c || '. '
        || 'Si mientras tanto quieres un paseo en ' || public._juntar_nomes(ativas, 'o') || ', solo escríbeme.';
  else
    oi := 'Olá' || coalesce(', ' || pn, '') || '! Obrigado pelo interesse.';
    txt := oi || ' Por enquanto o Bordazul só opera em ' || public._juntar_nomes(ativas, 'e') || ', ainda não em ' || nome_c || '. '
        || 'Já anotei seu contato e te aviso por aqui assim que abrirmos em ' || nome_c || '. '
        || 'Se quiser um passeio em ' || public._juntar_nomes(ativas, 'ou') || ' enquanto isso, é só me chamar.';
  end if;
  return jsonb_build_object('reconhecida', true, 'ativa', false, 'cidade', v_slug, 'cidade_nome', nome_c,
    'idioma', idi, 'novo', novo, 'cidades_ativas', to_jsonb(ativas), 'resposta', txt);
end $f$;

revoke all on function public.lista_espera_registrar(text, text, text, text) from public, anon, authenticated;
revoke all on function public.lista_espera_ler(text) from public, anon, authenticated;
revoke all on function public.cidades_ativas() from public, anon, authenticated;
grant execute on function public.lista_espera_registrar(text, text, text, text) to service_role;
grant execute on function public.lista_espera_ler(text) to service_role;
grant execute on function public.cidades_ativas() to service_role;
