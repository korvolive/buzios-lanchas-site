-- publicar: auto
-- Pacote padrão do fotógrafo (Rodrigo 2026-12-09): 20 fotos tratadas + 2 vídeos para todos; o fotógrafo escolhe só o prazo
-- (e marca se tem drone). Diária de R$ 300 a R$ 800 (antes 200). Idempotente.

update public.fotografos set qtd_fotos = 20, qtd_videos = 2 where qtd_fotos is distinct from 20 or qtd_videos is distinct from 2;
update public.fotografos set diaria = 300 where diaria < 300;

do $$
declare d text := pg_get_functiondef('public.fotografo_salvar(jsonb)'::regprocedure);
begin
  d := replace(d, 'd < 200 or d > 800', 'd < 300 or d > 800');
  if position('v.qtd_fotos := 20; v.qtd_videos := 2;' in d) = 0 then
    d := replace(d, '  update public.fotografos set nome = v.nome,', '  v.qtd_fotos := 20; v.qtd_videos := 2; -- pacote padrão (Rodrigo 2026-12-09)
  update public.fotografos set nome = v.nome,');
  end if;
  execute d;
end $$;
