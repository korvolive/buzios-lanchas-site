-- publicar: auto
-- Revisão geral 21/12/2026, terceiro lote. Idempotente.
-- Pix sem vencimento: quando o valor muda, o QR antigo é apagado no Asaas e o id fica anotado aqui; se ainda assim
-- entrar um Pix por ele, a função asaas avisa o administrador (antes o dinheiro entrava e ninguém ficava sabendo).
alter table public.pix_estatico add column if not exists qr_antigos text[] not null default '{}';
create index if not exists pix_estatico_qr_antigos on public.pix_estatico using gin (qr_antigos);
