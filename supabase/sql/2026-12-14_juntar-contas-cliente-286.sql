-- publicar: auto
-- 14/12/2026 (pedido 286, cliente do link da pre-reserva): o link criou a conta sozinho (sem e-mail) e depois o cliente
-- criou uma 2a conta pelo e-mail, que ficou presa esperando codigo. Junta numa so (ordem do Rodrigo): apaga a 2a conta
-- (so se continuar vazia, sem login e sem confirmar) e poe na conta boa o e-mail anotado, ja confirmado. Idempotente.
do $$
declare boa uuid := '57733252-5136-4bf5-845b-ad0b402e2e0f'; extra uuid := '9b70b0eb-f6f9-409e-aa78-cb00683abaee'; em text;
begin
  select lower(btrim(raw_user_meta_data->>'email_informado')) into em from auth.users where id = boa;
  if em is null then return; end if; -- ja feito
  delete from auth.users x where x.id = extra and lower(x.email) = em and x.email_confirmed_at is null and x.last_sign_in_at is null
     and not exists (select 1 from public.clientes c where c.user_id = x.id)
     and not exists (select 1 from public.pedidos p where p.cliente = x.id);
  if exists (select 1 from auth.users where lower(email) = em and id <> boa) then raise notice 'outra conta com o e-mail, nada feito'; return; end if;
  update auth.users set email = em, email_confirmed_at = coalesce(email_confirmed_at, now()),
         raw_user_meta_data = (raw_user_meta_data - 'email_informado' - 'sem_email') || jsonb_build_object('contas_juntadas_em', now()::text)
   where id = boa;
  update auth.identities set identity_data = identity_data || jsonb_build_object('email', em, 'email_verified', true)
   where user_id = boa and provider = 'email';
end $$;
