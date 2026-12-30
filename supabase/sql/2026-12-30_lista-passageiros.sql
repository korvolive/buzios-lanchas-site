-- publicar: auto
-- Lista de passageiros da AAEB (Rodrigo 30/12/2026, depois do acidente de 29/12): os passeios da Búzios Lanchas que embarcam no
-- Porto Veleiro, no Píer do Centro, no Píer do Golfinho e no Cais dos Pescadores precisam levar a lista de passageiros
-- (nome completo e CPF). BR Marina não precisa.
-- Como funciona (edge function "passageiros", rodada a cada 15 min):
--  1) na véspera, a partir das 10h (ou no dia, se o passeio foi fechado em cima da hora), o cliente recebe no WhatsApp oficial
--     o pedido da lista com um botão para preencher (página /passageiros/?t=...);
--  2) no dia, ~3 h antes, se ainda não preencheu, um lembrete; na Miss Bardot, ~1 h antes, se ainda faltar, o Rodrigo é avisado
--     com o link para preencher ele mesmo (se o cliente mandou os nomes no WhatsApp);
--  3) quando a lista é preenchida ou corrigida: Miss Bardot -> o Rodrigo recebe no WhatsApp o PDF já preenchido no modelo da AAEB,
--     para imprimir; lanchas parceiras -> o dono recebe só os nomes e documentos no WhatsApp (ele já tem a folha e preenche à mão).
-- Dados pessoais (LGPD): nomes e documentos são apagados 30 dias depois do passeio. Só o servidor lê a tabela.
-- Idempotente, sem dado de cliente.

create table if not exists public.listas_passageiros (
  id bigserial primary key,
  bloqueio_id bigint unique references public.bloqueios(id) on delete cascade, -- vazio só nas listas de teste
  token text not null unique default replace(gen_random_uuid()::text, '-', ''),     -- link do cliente (preencher)
  token_pdf text not null unique default replace(gen_random_uuid()::text, '-', ''), -- link do PDF (Rodrigo)
  passageiros jsonb not null default '[]'::jsonb,  -- [{nome, doc}]
  telefone_grupo text,
  teste jsonb,                 -- lista de teste (viagem fictícia): dados do passeio aqui, nada é enviado a cliente
  pedida_em timestamptz,       -- pedido enviado ao cliente
  pedida_status text,          -- ok | sem_numero | sem_modelo | falhou | ...
  lembrete_em timestamptz,
  preenchida_em timestamptz,
  atualizada_em timestamptz,
  salvamentos int not null default 0,
  pdf_enviado_em timestamptz,  -- último aviso "lista pronta" ao Rodrigo
  pdf_pendente boolean not null default false,
  falta_avisada_em timestamptz,
  apagada_em timestamptz,      -- nomes e documentos apagados (30 dias depois do passeio)
  criado_em timestamptz not null default now()
);
alter table public.listas_passageiros enable row level security;
revoke all on public.listas_passageiros from public, anon, authenticated;
grant all on public.listas_passageiros to service_role;
grant usage, select on sequence public.listas_passageiros_id_seq to service_role;

create table if not exists public.passageiros_config (
  id int primary key default 1 check (id = 1),
  ativo boolean not null default true,
  -- trechos do nome do local de embarque (sem acento, minúsculo) que pedem a lista
  embarques text[] not null default array['porto veleiro', 'pier do centro', 'golfinho', 'cais dos pescadores'],
  rodrigo_wa text,             -- vazio = segredos_app ALERTA_WA
  modelo_em timestamptz        -- última tentativa de criar os modelos do WhatsApp na Meta
);
-- nasce desligada: liga depois do teste ponta a ponta com viagem fictícia (update passageiros_config set ativo = true)
insert into public.passageiros_config (id, ativo) values (1, false) on conflict (id) do nothing;
alter table public.passageiros_config enable row level security;
revoke all on public.passageiros_config from public, anon, authenticated;
grant all on public.passageiros_config to service_role;

-- rodada a cada 15 minutos (chave interna, como as outras rodadas)
select cron.schedule('lista-passageiros', '7-59/15 * * * *', $c$
  select net.http_post(
    url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/passageiros',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-chave', (select chave from public.resgate_config where id = 1)),
    body := '{"acao":"rodada"}'::jsonb,
    timeout_milliseconds := 60000
  );
$c$);
