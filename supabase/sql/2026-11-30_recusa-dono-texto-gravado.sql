-- publicar: auto
-- Caso Jones (30/11): quando o dono recusa, a função dono-aprovacao avisa o cliente direto pela 360dialog, com as opções
-- livres. Essa mensagem não passa pela VPS, então o Lucas e o lembrete do vigia não sabiam da recusa (o Lucas mandou fotos
-- da lancha recusada e o lembrete perguntou por ela). Agora a função grava o texto enviado, as opções e o id da mensagem;
-- a ponte (/ler) e o briefing do vigia leem daqui. Mesmo para o aviso de demora do dono (que também oferece opções).
alter table public.aprovacoes_dono add column if not exists envio_texto text;
alter table public.aprovacoes_dono add column if not exists opcoes jsonb;
alter table public.aprovacoes_dono add column if not exists wa_msg_id text;
alter table public.aprovacoes_dono add column if not exists demora_texto text;
alter table public.aprovacoes_dono add column if not exists demora_opcoes jsonb;
alter table public.aprovacoes_dono add column if not exists demora_wa_msg_id text;

-- o caso que originou a mudança (consulta 280, Bubbles 29/12 diária): grava o que o cliente recebeu às 10:41
update public.aprovacoes_dono
   set opcoes = '[{"lancha":"jc-pescador-buzios","nome":"JC Pescador Buzios","cap":11,"preco":4400},{"lancha":"spartana","nome":"Spartana","cap":15,"preco":4250}]'::jsonb,
       envio_texto = coalesce(envio_texto, 'Olá, Jones. Infelizmente, enquanto finalizávamos a sua reserva, o dono da Bubbles acabou fechando 29 de dezembro (10:00 às 17:00) com outro cliente, e ela não está mais disponível nesse horário. Pedimos desculpas pelo transtorno.

Temos estas opções livres no mesmo horário:
- JC Pescador Buzios, até 11 pessoas, R$ 4.400
- Spartana, até 15 pessoas, R$ 4.250

Se quiser uma delas, é só responder aqui que seguimos com a reserva.')
 where consulta_id = 280 and opcoes is null;
