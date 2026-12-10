-- publicar: auto
-- Bug 10/12: salvar a ficha da lancha no app (salvar_lancha) trocava lanchas.dados inteiro pelo formulário,
-- que não tem "pesca" -> a Seafari perdeu a pesca e os kits às 16:19Z e o filtro "Permite pesca" sumiu da home.
-- Agora a pesca só muda por definir_pesca_lancha / definir_pesca_kits: salvar_lancha ignora "pesca" que vier
-- e mantém a que já estava. Também devolve a configuração da Seafari (5 kits, R$ 150 de neto por kit).
create or replace function public.salvar_lancha(l text, nome text, d jsonb, ativa boolean default true)
 returns text
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare cap int := (d->>'capacidade')::int; pes numeric := (d->>'pes')::numeric; tipo text := coalesce(nullif(d->>'tipo',''),'lancha');
begin
  if not e_admin() then raise exception 'so_admin'; end if;
  if l !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(l) > 40 then raise exception 'slug_invalido'; end if;
  if length(trim(coalesce(nome,''))) < 2 then raise exception 'nome_invalido'; end if;
  if tipo not in ('lancha','escuna') then raise exception 'tipo_invalido'; end if;
  if cap is null or cap < 1 or cap > (case when tipo='escuna' then 200 else 80 end) then raise exception 'capacidade_invalida'; end if;
  if pes is null or pes < 10 or pes > 200 or pes * 2 <> trunc(pes * 2) then raise exception 'pes_invalido'; end if;  -- inteiro ou meio pé
  if exists (select 1 from lanchas x where x.slug = l and x.dados is null) then raise exception 'lancha_do_codigo'; end if;
  d := d - 'pesca';  -- pesca não vem do formulário
  insert into lanchas (slug, nome, dados, ativa, oculta, atualizado_em) values (l, trim(nome), d, coalesce(ativa, true), true, now())
    on conflict (slug) do update set nome = excluded.nome,
      -- confirma_dono e pesca não estão no formulário: mantém o que já estava
      dados = (case when excluded.dados ? 'confirma_dono' or not (lanchas.dados ? 'confirma_dono') then excluded.dados
                   else excluded.dados || jsonb_build_object('confirma_dono', lanchas.dados->'confirma_dono') end)
              || case when lanchas.dados ? 'pesca' then jsonb_build_object('pesca', lanchas.dados->'pesca') else '{}'::jsonb end,
      ativa = excluded.ativa, atualizado_em = now();
  return l;
end $function$;

update public.lanchas set dados = dados || '{"pesca":{"ligada":true,"kits":5,"neto":150}}'::jsonb
 where slug = 'seafari' and dados is not null and not (dados ? 'pesca');
