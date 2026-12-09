-- publicar: auto
-- Pacote padrão do fotógrafo (Rodrigo 2026-12-09, 13:39): 25 fotos tratadas + 2 vídeos de drone para todos.
-- Drone deixa de ser opção: faz parte do pacote. Idempotente.

update public.fotografos set qtd_fotos = 25, qtd_videos = 2, drone = true
 where qtd_fotos is distinct from 25 or qtd_videos is distinct from 2 or drone is distinct from true;

do $$
declare d text := pg_get_functiondef('public.fotografo_salvar(jsonb)'::regprocedure);
begin
  d := replace(d, 'v.qtd_fotos := 20; v.qtd_videos := 2;', 'v.qtd_fotos := 25; v.qtd_videos := 2; v.drone := true;');
  if position('v.qtd_fotos := 25; v.qtd_videos := 2; v.drone := true;' in d) = 0 then
    d := replace(d, '  update public.fotografos set nome = v.nome,', '  v.qtd_fotos := 25; v.qtd_videos := 2; v.drone := true; -- pacote padrão (Rodrigo 2026-12-09)
  update public.fotografos set nome = v.nome,');
  end if;
  execute d;
end $$;
