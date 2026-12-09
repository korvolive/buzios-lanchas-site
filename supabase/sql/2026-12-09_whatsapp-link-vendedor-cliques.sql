-- publicar: auto
-- Rodrigo 2026-12-09 (cartão "Mostrar WhatsApp e medir cliques"): quem chega pelo QR/link de vendedor passa a ver os botões
-- verdes de WhatsApp (número oficial com "(ref. CODIGO)"). Para ver onde o visitante para, o site grava mais duas etapas:
--   lancha    = abriu a página de uma lancha;
--   wa_clique = tocou num botão de WhatsApp (o "Falar no WhatsApp" da faixa do vendedor continua como wa_vendedor).
-- O quadro "Resultado dos links e QR" ganha a coluna Lancha, e WhatsApp passa a contar quem tocou em qualquer WhatsApp
-- ou confirmou o código. Idempotente.

create or replace function public.funil_vendedor(p_cod text, p_etapa text, p_sid text)
 returns void language plpgsql security definer set search_path to 'public'
as $$
declare c text := upper(btrim(coalesce(p_cod, '')));
begin
  if p_etapa is null or p_etapa not in ('abriu','janela','fechou','form','codigo','wa_vendedor','reserva','conta','pedido','lancha','wa_clique') then return; end if;
  if c !~ '^[A-Z0-9]{2,14}$' or coalesce(p_sid, '') !~ '^[a-z0-9]{8,40}$' then return; end if;
  if not exists (select 1 from vendedores where codigo = c and ativo) then return; end if;
  if (select count(*) from vendedor_funil where criado_em > now() - interval '1 day') >= 5000 then return; end if; -- trava contra abuso
  insert into vendedor_funil (vendedor, etapa, sid) values (c, p_etapa, p_sid) on conflict do nothing;
end $$;
revoke all on function public.funil_vendedor(text, text, text) from public;
grant execute on function public.funil_vendedor(text, text, text) to anon, authenticated;

drop function if exists public.resultado_vendedores(int);
create function public.resultado_vendedores(p_dias int default 30)
 returns table(vendedor uuid, codigo text, parceiro boolean, abriu bigint, lancha bigint, whatsapp bigint, cadastros bigint, pedidos bigint, sinais bigint)
 language sql stable security definer set search_path to 'public'
as $$
  with d as (select now() - make_interval(days => greatest(1, least(coalesce(p_dias, 30), 400))) as ini),
  v as (select x.user_id, x.codigo, coalesce(x.parceiro, false) as parceiro from vendedores x where x.ativo and public.e_admin()),
  f as (select upper(fu.vendedor) as cod,
               count(distinct fu.sid) filter (where fu.etapa = 'abriu')  as abriu,
               count(distinct fu.sid) filter (where fu.etapa = 'lancha') as lancha,
               count(distinct fu.sid) filter (where fu.etapa in ('wa_clique', 'wa_vendedor', 'codigo')) as whatsapp
          from vendedor_funil fu, d where fu.criado_em > d.ini group by 1),
  c as (select cv.vendedor, count(*) as n from cliente_vendedor cv, d where cv.criado_em > d.ini group by 1),
  p as (select pe.vendedor, count(*) as n,
               count(*) filter (where pe.comprovante_em is not null
                 or exists (select 1 from pagamentos_asaas a where a.pedido = pe.id and a.pago_em is not null)
                 or exists (select 1 from pagamentos_pp g where g.pedido = pe.id and (g.pago_em is not null or g.captura is not null))) as pagos
          from pedidos pe, d where pe.vendedor is not null and pe.criado_em > d.ini group by 1),
  m as (select vm.vendedor, count(*) as n from vendas_manuais vm, d where vm.criado_em > d.ini group by 1)
  select v.user_id, v.codigo, v.parceiro,
         coalesce(f.abriu, 0), coalesce(f.lancha, 0), coalesce(f.whatsapp, 0), coalesce(c.n, 0),
         coalesce(p.n, 0) + coalesce(m.n, 0), coalesce(p.pagos, 0)
    from v
    left join f on f.cod = upper(v.codigo)
    left join c on c.vendedor = v.user_id
    left join p on p.vendedor = v.user_id
    left join m on m.vendedor = v.user_id
   order by 4 desc, 7 desc, 8 desc, v.codigo;
$$;
revoke all on function public.resultado_vendedores(int) from public, anon;
grant execute on function public.resultado_vendedores(int) to authenticated;
