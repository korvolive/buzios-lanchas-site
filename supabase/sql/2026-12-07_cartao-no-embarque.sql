-- publicar: auto
-- Rodrigo 2026-12-07: quase nenhum dono de lancha parceira tem máquina de cartão. O cliente precisa saber,
-- antes de chegar, como paga o restante (50%) ao responsável no embarque.
-- Cada lancha ganha a chave "Aceito cartão no embarque" (lanchas.cartao_embarque), que o dono da lancha
-- ou o administrador liga e desliga no painel. Miss Bardot começa ligada; as outras, desligadas.
-- Os avisos ao cliente dizem só o que é aceito (nunca "não aceita cartão"):
--   desligada: Pix ou dinheiro em espécie (estrangeiro: levar reais em espécie)
--   ligada:    Pix, dinheiro ou cartão
-- forma_resto_embarque(slug, idioma) devolve esse trecho pronto, para a VPS (véspera, 1 h antes, confirmação) e o Lucas.
-- Idempotente.

do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'lanchas' and column_name = 'cartao_embarque') then
    alter table public.lanchas add column cartao_embarque boolean not null default false;
    update public.lanchas set cartao_embarque = true where slug = 'miss-bardot';
  end if;
end $$;

-- dono da lancha ou administrador liga/desliga
create or replace function public.definir_cartao_embarque(s text, ligado boolean)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then raise exception 'login'; end if;
  if not (public.e_admin() or exists (select 1 from public.donos d where d.user_id = auth.uid() and d.lancha = s)) then
    raise exception 'so_dono_ou_admin';
  end if;
  update public.lanchas set cartao_embarque = coalesce(ligado, false), atualizado_em = now() where slug = s;
  if not found then raise exception 'lancha'; end if;
end $function$;

revoke all on function public.definir_cartao_embarque(text, boolean) from public, anon;
grant execute on function public.definir_cartao_embarque(text, boolean) to authenticated;

-- trecho pronto: "em Pix ou dinheiro em espécie" / "em Pix, dinheiro ou cartão" (PT/EN/ES)
create or replace function public.forma_resto_embarque(s text, idioma text default 'pt')
returns text
language sql
stable
set search_path to 'public'
as $function$
  select case
    when coalesce((select cartao_embarque from public.lanchas where slug = s), false) then
      case lower(left(coalesce(idioma, 'pt'), 2))
        when 'en' then 'by Pix, cash or card'
        when 'es' then 'por Pix, en efectivo o con tarjeta'
        else 'em Pix, dinheiro ou cartão' end
    else
      case lower(left(coalesce(idioma, 'pt'), 2))
        when 'en' then 'by Pix or in cash (please bring Brazilian reais)'
        when 'es' then 'por Pix o en efectivo (trae reales en efectivo)'
        else 'em Pix ou dinheiro em espécie' end
  end
$function$;

grant execute on function public.forma_resto_embarque(text, text) to anon, authenticated, service_role;
