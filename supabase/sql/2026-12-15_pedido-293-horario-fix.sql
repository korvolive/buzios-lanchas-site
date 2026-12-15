-- Pedido 293: o horário 14:30-18:30 não gravou no primeiro SQL (o gatilho pedido_oferta desfaz hora de quem não é admin/servidor).
-- Grava como servidor, no pedido e na pré-reserva (anotacoes do bloqueio).
do $$
declare p public.pedidos%rowtype;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('buzios.troca', '1', true);
  perform set_config('app.auto_op', '1', true);
  update public.pedidos set hora_ini = '14:30', hora_fim = '18:30', atualizado_em = now() where id = 293;
  select * into p from public.pedidos where id = 293;
  if coalesce(p.hora_ini::text, '') not like '14:30%' or coalesce(p.hora_fim::text, '') not like '18:30%' then
    raise exception 'pedido: horário não gravou (%-%)', p.hora_ini, p.hora_fim;
  end if;
  if p.bloqueio_id is not null then
    update public.anotacoes set hora_ini = '14:30', hora_fim = '18:30' where bloqueio_id = p.bloqueio_id;
    if not exists (select 1 from public.anotacoes where bloqueio_id = p.bloqueio_id and hora_ini::text like '14:30%' and hora_fim::text like '18:30%') then
      raise exception 'pré-reserva: horário não gravou';
    end if;
  end if;
end $$;
