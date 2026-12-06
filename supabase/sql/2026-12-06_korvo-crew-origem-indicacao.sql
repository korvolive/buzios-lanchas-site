-- publicar: auto
-- Rodrigo 2026-12-06: deixar o funil do KORVO testado e limpo antes do tráfego pago.
-- 1) Contagem por origem: quem entrou por link de indicação (ref_) sem origem de anúncio aparece como 'indicacao'.
-- 2) Apaga os cadastros de teste do bot (ids fictícios 1000000001 a 1000000009, criados em testes de 03/12 e 06/12).
--    Nenhum id real do Telegram fica nessa faixa de teste usada aqui; as origens saem junto (on delete cascade).
-- Idempotente.

update public.korvo_crew_membros set ref = null where ref ~ '^100000000[0-9]$';
delete from public.korvo_crew_membros where tg_id ~ '^100000000[0-9]$';

create or replace function public.korvo_crew_origem(p_chave text, p_op text, p_args jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $f$
declare
  a jsonb := coalesce(p_args, '{}'::jsonb);
  v_uid text := nullif(a->>'uid', '');
  v_org text := lower(left(coalesce(a->>'origem', ''), 48));
begin
  if p_chave is null or encode(extensions.digest(p_chave, 'sha256'), 'hex')
       <> 'b658d1829d459b1fcf1e92001f32faba48f43958576a93e8a3b13b298a4dfefc' then
    raise exception 'chave invalida' using errcode = '42501';
  end if;

  -- grava a origem só na primeira vez (precisa o membro já existir, criado pelo 'tocar')
  if p_op = 'gravar' then
    if v_uid is null or v_uid !~ '^[0-9]{1,20}$' then return jsonb_build_object('ok', false, 'motivo', 'uid_invalido'); end if;
    if v_org !~ '^[a-z0-9_]{1,48}$' then return jsonb_build_object('ok', false, 'motivo', 'origem_invalida'); end if;
    if not exists (select 1 from korvo_crew_membros where tg_id = v_uid) then
      return jsonb_build_object('ok', false, 'motivo', 'sem_membro');
    end if;
    insert into korvo_crew_origens (tg_id, origem) values (v_uid, v_org) on conflict (tg_id) do nothing;
    return jsonb_build_object('ok', found, 'origem', (select origem from korvo_crew_origens where tg_id = v_uid));

  -- por origem: quantos abriram o bot e quantos entraram na Crew (com conta MT5)
  elsif p_op = 'contagem' then
    return coalesce((select jsonb_agg(x order by x.inicios desc) from (
      select coalesce(o.origem, case when m.ref is not null then 'indicacao' else 'sem_origem' end) as origem,
             count(*) as inicios,
             count(*) filter (where m.status = 'ok') as membros
        from korvo_crew_membros m left join korvo_crew_origens o on o.tg_id = m.tg_id
       group by 1) x), '[]'::jsonb);
  end if;

  raise exception 'operacao desconhecida: %', p_op;
end $f$;

revoke all on function public.korvo_crew_origem(text, text, jsonb) from public;
grant execute on function public.korvo_crew_origem(text, text, jsonb) to anon, authenticated, service_role;
