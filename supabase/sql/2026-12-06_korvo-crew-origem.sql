-- publicar: auto
-- Rodrigo 2026-12-06 (tráfego pago do KORVO): o @KorvoCrewBot passa a guardar de onde cada pessoa veio
-- (link t.me/KorvoCrewBot?start=src_<origem>, um por canal/anúncio, e start=src_site_... vindo do korvoforex.com),
-- para medir custo por membro de cada fonte antes de gastar.
-- Função separada da korvo_crew_api para não mexer na que já roda; mesma chave (só o hash fica aqui).
-- Segurança: tabela com RLS e sem política (ninguém lê/escreve direto pela API); origem validada no servidor
-- (só a-z, 0-9 e _, até 48); vale a primeira origem de cada pessoa (não troca depois); não guarda dado pessoal novo.
-- Idempotente.

create table if not exists public.korvo_crew_origens (
  tg_id   text primary key references public.korvo_crew_membros(tg_id) on delete cascade,
  origem  text not null check (origem ~ '^[a-z0-9_]{1,48}$'),
  criado  timestamptz not null default now()
);
create index if not exists korvo_crew_origens_origem on public.korvo_crew_origens (origem);
alter table public.korvo_crew_origens enable row level security;
revoke all on public.korvo_crew_origens from anon, authenticated;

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
      select coalesce(o.origem, 'sem_origem') as origem,
             count(*) as inicios,
             count(*) filter (where m.status = 'ok') as membros
        from korvo_crew_membros m left join korvo_crew_origens o on o.tg_id = m.tg_id
       where m.tg_id !~ '^100000000[0-9]$'   -- linhas de teste antigas
       group by 1) x), '[]'::jsonb);
  end if;

  raise exception 'operacao desconhecida: %', p_op;
end $f$;

revoke all on function public.korvo_crew_origem(text, text, jsonb) from public;
grant execute on function public.korvo_crew_origem(text, text, jsonb) to anon, authenticated, service_role;
