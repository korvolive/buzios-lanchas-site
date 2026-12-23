-- publicar: auto
-- Conserto (23/12/2026): ao gravar o Joel como dono da Búzios Jet Ski, os 5 jet skis não passaram para a conta dele.
-- Causa: o gatilho da empresa rodava ANTES de gravar e os jet skis ainda liam o dono antigo (vazio).
-- Agora a troca dos jet skis roda DEPOIS de gravar a empresa. Idempotente.
create or replace function public.tg_jetski_empresa_dono()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  new.atualizado_em := now();
  return new;
end $function$;
revoke all on function public.tg_jetski_empresa_dono() from public, anon, authenticated;

create or replace function public.tg_jetski_empresa_dono_depois()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  if new.dono is distinct from old.dono then
    -- o gatilho jetski_0_empresa de cada jet ski lê o dono novo (já gravado) e põe nele; sem conta: todos escondidos
    update public.jetskis set oculto = (oculto or new.dono is null), atualizado_em = now();
  end if;
  return null;
end $function$;
revoke all on function public.tg_jetski_empresa_dono_depois() from public, anon, authenticated;
drop trigger if exists jetski_empresa_dono_depois on public.jetski_empresa;
create trigger jetski_empresa_dono_depois after update on public.jetski_empresa
  for each row execute function public.tg_jetski_empresa_dono_depois();

-- acerta agora os que ficaram com o dono antigo
update public.jetskis set atualizado_em = now()
 where dono is distinct from (select e.dono from public.jetski_empresa e where e.id = 1);
