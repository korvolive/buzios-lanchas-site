-- publicar: auto
-- Rodrigo 01/01/2027 00:41 BRT recebeu 3 pushes "Atenção no sistema: sinal pago e pedido cancelado" (pedidos 445, 451, 452).
-- Ele já tinha resolvido esses pagamentos por fora em 31/12 ("foram resolvidos os pagamentos já"), mas não havia marca no banco,
-- então o asaas-saude repetia o aviso toda virada de dia. Agora existe a marca "resolvido por fora" (não é estorno nem crédito):
-- o pedido marcado sai do alerta pago_em_cancelado. Idempotente.
create table if not exists public.saude_resolvidos (
  t text not null,
  ref text not null,
  motivo text not null,
  em timestamptz not null default now(),
  primary key (t, ref)
);
alter table public.saude_resolvidos enable row level security;
revoke all on public.saude_resolvidos from public, anon, authenticated;
grant all on public.saude_resolvidos to service_role;

insert into public.saude_resolvidos (t, ref, motivo) values
  ('pago_em_cancelado', '445', 'resolvido fora pelo Rodrigo (31/12/2026 00:25 BRT)'),
  ('pago_em_cancelado', '451', 'resolvido fora pelo Rodrigo (31/12/2026 00:25 BRT)'),
  ('pago_em_cancelado', '452', 'resolvido fora pelo Rodrigo (31/12/2026 00:25 BRT)')
on conflict (t, ref) do nothing;

do $do$
declare f text;
begin
  f := pg_get_functiondef('public.revisao_dados()'::regprocedure);
  if position('resolvido_ok' in f) = 0 then
    f := replace(f, $a$/* estornado_ok */$a$,
      $a$/* estornado_ok */
   and not exists (select 1 from saude_resolvidos z where z.t = 'pago_em_cancelado' and z.ref = p.id::text) /* resolvido_ok */$a$);
    if position('resolvido_ok' in f) = 0 then raise exception 'revisao_dados: trecho estornado_ok não encontrado'; end if;
    execute f;
  end if;
end $do$;
