// WhatsApp oficial (360dialog) dos avisos do fotógrafo (Rodrigo 2026-12-15, fase 2): sai junto com o push e o e-mail que já existem.
// Só modelos de Utilidade (a mensagem livre fora das 24 h não chega). Os modelos são criados aqui mesmo, no máximo 1 tentativa a cada 24 h
// (resgate_config.foto_modelo_em); enquanto a Meta não aprova, o envio pelo WhatsApp fica de fora e o resto sai normal.
// Textos aprovados pelo Rodrigo em 2026-12-15 (arquivo 05-Site/2026-12-09_fotografo/2026-12-13_fase2-whatsapp-lucas-teste.md).
// deno-lint-ignore-file no-explicit-any
import type { SupabaseClient } from "npm:@supabase/supabase-js@2.45.4";

const D360 = "https://waba-v2.360dialog.io";
const SITE = "https://www.lanchaembuzios.com.br";
const ES_DDI = ["34", "51", "52", "53", "54", "56", "57", "58", "502", "503", "504", "505", "506", "507", "591", "593", "595", "598"];
const PT_DDI = ["351", "244", "258", "238", "245", "239", "670"];
export const LC: Record<string, string> = { pt: "pt_BR", en: "en", es: "es" };

// "+" na frente = já vem com o DDI (estrangeiro não ganha 55); sem "+": número brasileiro (zero da operadora/DDD sai)
export function waNum(s: unknown) {
  const r = String(s ?? "").trim();
  let d = r.replace(/\D/g, "");
  if (r.startsWith("+")) return d.length >= 10 && d.length <= 15 ? d : "";
  d = d.replace(/^0+/, "");
  if (/^5555\d{10,11}$/.test(d)) d = d.slice(2);
  if ((d.length === 10 || d.length === 11) && !d.startsWith("55")) d = "55" + d;
  return d.length >= 12 && d.length <= 15 ? d : "";
}
// língua do cliente: a da conta, conferida com o DDI (igual ao dono-aprovacao)
export const langCli = (lang: unknown, to: string) => {
  const pt = to.startsWith("55") || PT_DDI.some(d => to.startsWith(d));
  const l = String(lang || "");
  if (["pt", "en", "es"].includes(l) && !(l === "pt" && !pt)) return l;
  return pt ? "pt" : ES_DDI.some(d => to.startsWith(d)) ? "es" : "en";
};

type Modelo = { txt: Record<string, string>; ex: Record<string, string[]>; botao?: { texto: Record<string, string>; url: string; ex?: string } };
const BT_APP = { texto: { pt_BR: "Ver meus passeios" }, url: `${SITE}/login/` };
export const MODELOS: Record<string, Modelo> = {
  foto_passeio_confirmado: {
    txt: { pt_BR: "Olá, {{1}}! Você tem um passeio confirmado como fotógrafo: {{2}}, {{3}}, {{4}}. Embarque: {{5}}. Os detalhes e o contato do cliente estão no app." },
    ex: { pt_BR: ["Beatriz", "Miss Bardot", "20/12/2026", "manhã (10h às 14h)", "Porto Veleiro"] }, botao: BT_APP,
  },
  foto_passeio_alterado: {
    txt: { pt_BR: "Olá, {{1}}. O passeio da {{2}} mudou. Agora é {{3}}, {{4}}, embarque {{5}}. Confira no app." },
    ex: { pt_BR: ["Beatriz", "Miss Bardot", "21/12/2026", "tarde (14h às 18h)", "Píer do Golfinho"] }, botao: BT_APP,
  },
  foto_passeio_amanha: {
    txt: { pt_BR: "Olá, {{1}}! Amanhã você fotografa o passeio da {{2}}, {{3}}. Embarque: {{4}}. Chegue uns minutos antes." },
    ex: { pt_BR: ["Beatriz", "Miss Bardot", "manhã (10h às 14h)", "Porto Veleiro"] }, botao: BT_APP,
  },
  foto_escolher_equipe: {
    txt: { pt_BR: "Olá, {{1}}. Amanhã tem passeio na {{2}}, {{3}}, e ainda falta escolher no app quem da sua equipe vai." },
    ex: { pt_BR: ["Beatriz", "Miss Bardot", "manhã (10h às 14h)"] }, botao: { texto: { pt_BR: "Escolher agora" }, url: `${SITE}/login/` },
  },
  foto_perfil_pendente: {
    txt: { pt_BR: "Olá, {{1}}! Para o seu perfil de fotógrafo aparecer no site da Búzios Lanchas, ainda falta completar no app: {{2}}. Depois de preenchido, a Búzios Lanchas confere e libera o seu perfil." },
    ex: { pt_BR: ["Beatriz", "sua diária, o prazo de entrega e 2 exemplos do seu trabalho"] }, botao: { texto: { pt_BR: "Completar meu perfil" }, url: `${SITE}/login/` },
  },
  foto_contato_cliente: {
    txt: {
      pt_BR: "Olá, {{1}}! A fotografia do seu passeio na {{2}} em {{3}} fica com {{4}}. WhatsApp: {{5}}. O fotógrafo embarca e desembarca com vocês e ocupa um lugar na lancha.",
      en: "Hi {{1}}! The photos of your tour on {{2}} on {{3}} will be taken by {{4}}. WhatsApp: {{5}}. The photographer boards and gets off with you and takes one seat on the boat.",
      es: "¡Hola, {{1}}! Las fotos de tu paseo en {{2}} el {{3}} quedan a cargo de {{4}}. WhatsApp: {{5}}. El fotógrafo embarca y desembarca con ustedes y ocupa un lugar en la lancha.",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "MIDVERSA TEAM", "(21) 99999-0000"], en: ["Ana", "Miss Bardot", "20/12/2026", "MIDVERSA TEAM", "+55 21 99999-0000"], es: ["Ana", "Miss Bardot", "20/12/2026", "MIDVERSA TEAM", "+55 21 99999-0000"] },
  },
  // barman (Rodrigo 2026-12-16): mesmos avisos do fotógrafo empresa, com o que levar
  bar_passeio_confirmado: {
    txt: { pt_BR: "Olá, {{1}}! A sua empresa tem barman confirmado no passeio da {{2}}: {{3}}, {{4}}. Embarque: {{5}}. Pessoas: {{6}}. Levar: {{7}}. Escolha no app quem da equipe vai." },
    ex: { pt_BR: ["Cocktail & Dreams", "Miss Bardot", "20/12/2026", "diária (10h às 17h)", "Porto Veleiro", "12", "2x Absolut (1 L), 1x Frutas para drinks"] }, botao: BT_APP,
  },
  bar_passeio_alterado: {
    txt: { pt_BR: "Olá, {{1}}. O passeio da {{2}} com barman da sua empresa mudou. Agora é {{3}}, {{4}}, embarque {{5}}. Confira no app." },
    ex: { pt_BR: ["Cocktail & Dreams", "Miss Bardot", "21/12/2026", "diária (10h às 17h)", "Píer do Golfinho"] }, botao: BT_APP,
  },
  bar_passeio_amanha: {
    txt: { pt_BR: "Olá, {{1}}! Amanhã tem barman da sua empresa no passeio da {{2}}, {{3}}. Embarque: {{4}}. Levar: {{5}}. O barman deve chegar uns minutos antes." },
    ex: { pt_BR: ["Cocktail & Dreams", "Miss Bardot", "diária (10h às 17h)", "Porto Veleiro", "só o serviço, o cliente leva as bebidas"] }, botao: BT_APP,
  },
  bar_amanha_escolher: {
    txt: { pt_BR: "Olá, {{1}}! Amanhã tem barman da sua empresa no passeio da {{2}}, {{3}}. Embarque: {{4}}. Levar: {{5}}. Ainda falta escolher no app quem da equipe vai." },
    ex: { pt_BR: ["Cocktail & Dreams", "Miss Bardot", "diária (10h às 17h)", "Porto Veleiro", "2x Absolut (1 L)"] }, botao: { texto: { pt_BR: "Escolher agora" }, url: `${SITE}/login/` },
  },
  bar_contato_cliente: {
    txt: {
      pt_BR: "Olá, {{1}}! O barman do seu passeio na {{2}} em {{3}} vem da {{4}}. WhatsApp: {{5}}. Ele leva os itens que você escolheu, embarca e desembarca com vocês e ocupa um lugar na lancha.",
      en: "Hi {{1}}! The bartender for your tour on {{2}} on {{3}} comes from {{4}}. WhatsApp: {{5}}. They bring the items you chose, board and get off with you and take one seat on the boat.",
      es: "¡Hola, {{1}}! El barman de tu paseo en {{2}} el {{3}} viene de {{4}}. WhatsApp: {{5}}. Lleva los ítems que elegiste, embarca y desembarca con ustedes y ocupa un lugar en la lancha.",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "Cocktail & Dreams", "(21) 99999-0000"], en: ["Ana", "Miss Bardot", "20/12/2026", "Cocktail & Dreams", "+55 21 99999-0000"], es: ["Ana", "Miss Bardot", "20/12/2026", "Cocktail & Dreams", "+55 21 99999-0000"] },
  },
  // Búzios Jet Ski (Rodrigo 2026-12-23): a empresa fica sabendo pelo WhatsApp de cada jet ski reservado, mudado, cancelado e na véspera
  jet_passeio_confirmado: {
    txt: { pt_BR: "Olá, {{1}}! Jet ski reservado no passeio da {{2}}: {{3}}, jet ski das {{4}}. Embarque da lancha: {{5}}. Pessoas no passeio: {{6}}. Leve o jet ski até a lancha nesse horário. Os detalhes estão no app." },
    ex: { pt_BR: ["Búzios Jet Ski", "Miss Bardot", "20/12/2026", "11h às 12h (Jet ski 2)", "Porto Veleiro", "10"] }, botao: BT_APP,
  },
  jet_passeio_alterado: {
    txt: { pt_BR: "Olá, {{1}}. O jet ski reservado no passeio da {{2}} mudou. Agora é {{3}}, jet ski das {{4}}, embarque {{5}}. Confira no app." },
    ex: { pt_BR: ["Búzios Jet Ski", "Miss Bardot", "21/12/2026", "15h às 16h (Jet ski 2)", "Píer do Golfinho"] }, botao: BT_APP,
  },
  jet_passeio_amanha: {
    txt: { pt_BR: "Olá, {{1}}! Amanhã tem jet ski no passeio da {{2}}, das {{3}}. Embarque da lancha: {{4}}. Chegue uns minutos antes." },
    ex: { pt_BR: ["Búzios Jet Ski", "Miss Bardot", "11h às 12h (Jet ski 2)", "Porto Veleiro"] }, botao: BT_APP,
  },
  jet_passeio_cancelado: {
    txt: { pt_BR: "Olá, {{1}}. O jet ski do passeio da {{2}} em {{3}} ({{4}}) foi cancelado. Não precisa levar. Confira no app." },
    ex: { pt_BR: ["Búzios Jet Ski", "Miss Bardot", "20/12/2026", "11h às 12h, Jet ski 2"] }, botao: BT_APP,
  },
  // cliente (Rodrigo 2026-12-23): jet ski adicionado depois e pago; jet ski trocado pela empresa (o outro teve um problema) sem custo
  jet_depois_cliente: {
    txt: {
      pt_BR: "Olá, {{1}}! Jet ski confirmado no seu passeio na {{2}} em {{3}}, das {{4}}. Um instrutor da Búzios Jet Ski leva o jet ski até a lancha e acompanha vocês o tempo todo. Bom passeio!",
      en: "Hi {{1}}! Jet ski confirmed for your tour on {{2}} on {{3}}, from {{4}}. An instructor from Búzios Jet Ski brings the jet ski to the boat and stays with you the whole time. Enjoy your tour!",
      es: "¡Hola, {{1}}! Jet ski confirmado en tu paseo en {{2}} el {{3}}, de {{4}}. Un instructor de Búzios Jet Ski lleva el jet ski hasta la lancha y los acompaña todo el tiempo. ¡Buen paseo!",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "11h às 12h"], en: ["Ana", "Miss Bardot", "20/12/2026", "11 am to 12 pm"], es: ["Ana", "Miss Bardot", "20/12/2026", "11h a 12h"] },
  },
  // Rodrigo 2027-01-01: confirmação + contato numa mensagem só ao cliente (antes saíam jet_depois_cliente e jet_contato_cliente separadas)
  jet_confirmado_cliente: {
    txt: {
      pt_BR: "Olá, {{1}}! Jet ski confirmado no seu passeio na {{2}} em {{3}}, das {{4}}. Um instrutor da Búzios Jet Ski leva o jet ski até a lancha e acompanha vocês o tempo todo. WhatsApp deles: {{5}}. Fale com eles no dia para combinar em que praia a lancha vai estar. Bom passeio!",
      en: "Hi {{1}}! Jet ski confirmed for your tour on {{2}} on {{3}}, from {{4}}. An instructor from Búzios Jet Ski brings the jet ski to the boat and stays with you the whole time. Their WhatsApp: {{5}}. Message them on the day to tell them which beach the boat is at. Enjoy your tour!",
      es: "¡Hola, {{1}}! Jet ski confirmado en tu paseo en {{2}} el {{3}}, de {{4}}. Un instructor de Búzios Jet Ski lleva el jet ski hasta la lancha y los acompaña todo el tiempo. Su WhatsApp: {{5}}. Escríbeles el día del paseo para decirles en qué playa está la lancha. ¡Buen paseo!",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "11h às 12h", "(22) 99999-0000"], en: ["Ana", "Miss Bardot", "20/12/2026", "11 am to 12 pm", "+55 22 99999-0000"], es: ["Ana", "Miss Bardot", "20/12/2026", "11h a 12h", "+55 22 99999-0000"] },
  },
  // contatos (Rodrigo 2026-12-25): cliente e Búzios Jet Ski combinam em que praia a lancha vai estar
  jet_contato_cliente: {
    txt: {
      pt_BR: "Olá, {{1}}! O jet ski do seu passeio na {{2}} em {{3}}, das {{4}}, é da Búzios Jet Ski. WhatsApp deles: {{5}}. Fale com eles no dia para combinar em que praia a lancha vai estar, assim o instrutor encosta no lugar certo.",
      en: "Hi {{1}}! The jet ski for your tour on {{2}} on {{3}}, from {{4}}, is from Búzios Jet Ski. Their WhatsApp: {{5}}. Message them on the day to tell them which beach the boat is at, so the instructor meets you in the right place.",
      es: "¡Hola, {{1}}! La moto de agua de tu paseo en {{2}} el {{3}}, de {{4}}, es de Búzios Jet Ski. Su WhatsApp: {{5}}. Escríbeles el día del paseo para decirles en qué playa está la lancha, así el instructor llega al lugar correcto.",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "11h às 12h", "(22) 99999-0000"], en: ["Ana", "Miss Bardot", "20/12/2026", "11 am to 12 pm", "+55 22 99999-0000"], es: ["Ana", "Miss Bardot", "20/12/2026", "11h a 12h", "+55 22 99999-0000"] },
  },
  jet_contatos_empresa: {
    txt: { pt_BR: "Olá, {{1}}! Contatos do jet ski no passeio da {{2}} em {{3}}, das {{4}}. Cliente: {{5}}, WhatsApp {{6}}. Marinheiro da lancha: {{7}}. Combine com eles em que praia a lancha vai estar para encostar." },
    ex: { pt_BR: ["Búzios Jet Ski", "Miss Bardot", "20/12/2026", "11h às 12h", "Ana Souza", "(21) 99999-0000", "Carlos · (22) 98888-0000"] }, botao: BT_APP,
  },
  jet_trocado_superior: {
    txt: {
      pt_BR: "Olá, {{1}}! Uma boa notícia sobre o seu passeio na {{2}} em {{3}}: trocamos o seu jet ski por um modelo superior, o {{4}}, sem nenhum custo a mais. O horário continua o mesmo, das {{5}}. Bom passeio!",
      en: "Hi {{1}}! Good news about your tour on {{2}} on {{3}}: we upgraded your jet ski to a better model, the {{4}}, at no extra cost. The time stays the same, from {{5}}. Enjoy your tour!",
      es: "¡Hola, {{1}}! Una buena noticia sobre tu paseo en {{2}} el {{3}}: cambiamos tu jet ski por un modelo superior, el {{4}}, sin ningún costo adicional. El horario sigue igual, de {{5}}. ¡Buen paseo!",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "Sea-Doo GTX", "11h às 12h"], en: ["Ana", "Miss Bardot", "20/12/2026", "Sea-Doo GTX", "11 am to 12 pm"], es: ["Ana", "Miss Bardot", "20/12/2026", "Sea-Doo GTX", "11h a 12h"] },
  },
  jet_trocado_cliente: {
    txt: {
      pt_BR: "Olá, {{1}}! Sobre o seu passeio na {{2}} em {{3}}: o seu jet ski foi trocado por outro do mesmo nível, o {{4}}, sem nenhum custo. O horário continua o mesmo, das {{5}}. Bom passeio!",
      en: "Hi {{1}}! About your tour on {{2}} on {{3}}: your jet ski was switched to another one of the same level, the {{4}}, at no cost. The time stays the same, from {{5}}. Enjoy your tour!",
      es: "¡Hola, {{1}}! Sobre tu paseo en {{2}} el {{3}}: tu jet ski fue cambiado por otro del mismo nivel, el {{4}}, sin ningún costo. El horario sigue igual, de {{5}}. ¡Buen paseo!",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "Sea-Doo Spark", "11h às 12h"], en: ["Ana", "Miss Bardot", "20/12/2026", "Sea-Doo Spark", "11 am to 12 pm"], es: ["Ana", "Miss Bardot", "20/12/2026", "Sea-Doo Spark", "11h a 12h"] },
  },
  bar_contato_cliente_sem: {
    txt: {
      pt_BR: "Olá, {{1}}! O barman do seu passeio na {{2}} em {{3}} vem da {{4}}. WhatsApp: {{5}}. Nenhuma bebida está incluída: levem as bebidas que quiserem. O barman ocupa um lugar na lancha.",
      en: "Hi {{1}}! The bartender for your tour on {{2}} on {{3}} comes from {{4}}. WhatsApp: {{5}}. No drinks are included: bring the drinks you want. The bartender takes one seat on the boat.",
      es: "¡Hola, {{1}}! El barman de tu paseo en {{2}} el {{3}} viene de {{4}}. WhatsApp: {{5}}. Ninguna bebida está incluida: lleven las bebidas que quieran. El barman ocupa un lugar en la lancha.",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "20/12/2026", "Cocktail & Dreams", "(21) 99999-0000"], en: ["Ana", "Miss Bardot", "20/12/2026", "Cocktail & Dreams", "+55 21 99999-0000"], es: ["Ana", "Miss Bardot", "20/12/2026", "Cocktail & Dreams", "+55 21 99999-0000"] },
  },
  // mercado parceiro (Rodrigo 2026-12-18, Duo Market): entrega de bebidas e comidas na lancha
  merc_entrega_confirmada: {
    txt: { pt_BR: "Olá, {{1}}! Entrega paga pela Búzios Lanchas na lancha {{2}}: {{3}}, {{4}}. Embarque: {{5}}. Cliente: {{6}}. Levar: {{7}}. Você recebe {{8}}. Entregue antes do início e marque no app." },
    ex: { pt_BR: ["Duo Market", "Miss Bardot", "20/12/2026", "diária (10h às 17h)", "Porto Veleiro", "Ana Souza", "12 un. Heineken long neck (330 ml), 1x Gin Tanqueray (750 ml)", "R$ 219"] }, botao: BT_APP,
  },
  merc_entrega_alterada: {
    txt: { pt_BR: "Olá, {{1}}. A entrega na lancha {{2}} mudou. Agora é {{3}}, {{4}}, embarque {{5}}. Confira no app." },
    ex: { pt_BR: ["Duo Market", "Miss Bardot", "21/12/2026", "diária (10h às 17h)", "Píer do Golfinho"] }, botao: BT_APP,
  },
  merc_entrega_amanha: {
    txt: { pt_BR: "Olá, {{1}}! Amanhã tem entrega na lancha {{2}}, {{3}}. Embarque: {{4}}. Levar: {{5}}. Entregue antes do início e marque no app." },
    ex: { pt_BR: ["Duo Market", "Miss Bardot", "diária (10h às 17h)", "Porto Veleiro", "12 un. Heineken long neck (330 ml), 1x Gin Tanqueray (750 ml)"] }, botao: BT_APP,
  },
  // Rodrigo 18/12: o pedido chega organizado para o dono (Thiago) e para o delivery do mercado: lancha, data, horário, local + mapa, contato do cliente e do marinheiro, itens
  merc_entrega_nova2: {
    txt: { pt_BR: "Nova entrega da Búzios Lanchas para o {{1}}.\n\nLancha: {{2}}\nData: {{3}}\nEntregar ao cliente até: {{4}}\nLocal de entrega: {{5}}\nCliente: {{6}}\nMarinheiro: {{7}}\n\nLevar: {{8}}\n\nChegue ao local de embarque pelo menos 15 minutos antes do horário do passeio e entregue ao cliente. Não chegue em cima da hora: atrasa o passeio. A lancha fica na água e o marinheiro não desce para receber. Combine o encontro com o cliente pelo WhatsApp." },
    ex: { pt_BR: ["Duo Market", "Miss Bardot", "20/12/2026", "9h45 · passeio diária (10h às 17h)", "Porto Veleiro, https://maps.app.goo.gl/exemplo", "Ana Souza, (21) 99999-0000", "João, (22) 99999-1111", "12 un. Heineken long neck (330 ml), 1x Gin Tanqueray (750 ml)"] }, botao: BT_APP,
  },
  merc_entrega_mudou2: {
    txt: { pt_BR: "A entrega da Búzios Lanchas para o {{1}} mudou. Veja como ficou:\n\nLancha: {{2}}\nData: {{3}}\nEntregar ao cliente até: {{4}}\nLocal de entrega: {{5}}\nCliente: {{6}}\nMarinheiro: {{7}}\n\nLevar: {{8}}\n\nChegue ao local de embarque pelo menos 15 minutos antes do horário do passeio e entregue ao cliente. Não chegue em cima da hora: atrasa o passeio. A lancha fica na água e o marinheiro não desce para receber. Combine o encontro com o cliente pelo WhatsApp." },
    ex: { pt_BR: ["Duo Market", "Miss Bardot", "20/12/2026", "9h45 · passeio diária (10h às 17h)", "Porto Veleiro, https://maps.app.goo.gl/exemplo", "Ana Souza, (21) 99999-0000", "João, (22) 99999-1111", "12 un. Heineken long neck (330 ml), 1x Gin Tanqueray (750 ml)"] }, botao: BT_APP,
  },
  merc_entrega_lembrete2: {
    txt: { pt_BR: "Lembrete: amanhã tem entrega da Búzios Lanchas para o {{1}}.\n\nLancha: {{2}}\nData: {{3}}\nEntregar ao cliente até: {{4}}\nLocal de entrega: {{5}}\nCliente: {{6}}\nMarinheiro: {{7}}\n\nLevar: {{8}}\n\nChegue ao local de embarque pelo menos 15 minutos antes do horário do passeio e entregue ao cliente. Não chegue em cima da hora: atrasa o passeio. A lancha fica na água e o marinheiro não desce para receber. Combine o encontro com o cliente pelo WhatsApp." },
    ex: { pt_BR: ["Duo Market", "Miss Bardot", "20/12/2026", "9h45 · passeio diária (10h às 17h)", "Porto Veleiro, https://maps.app.goo.gl/exemplo", "Ana Souza, (21) 99999-0000", "João, (22) 99999-1111", "12 un. Heineken long neck (330 ml), 1x Gin Tanqueray (750 ml)"] }, botao: BT_APP,
  },
  // Rodrigo 18/12: a lista de itens nunca é cortada. Se não couber na mensagem da entrega (a Meta aceita até 1024 caracteres), o resto vem
  // nesta, numerado em sequência, quantas vezes precisar
  merc_entrega_itens: {
    txt: { pt_BR: "Continuação da lista de itens da entrega na lancha {{1}} em {{2}} ({{3}}):\n\n{{4}}\n\nConfira cada item ao separar o pedido." },
    ex: { pt_BR: ["Miss Bardot", "20/12/2026", "parte 2 de 2", "13) 2 un. Picanha Bassi (peça de cerca de 1 a 1,3 kg); 14) 1 un. Pão de alho Santa Massa (pacote)"] },
  },
  // Rodrigo 18/12: entrega é ao CLIENTE no local de embarque, cliente chega 15 min antes, Duo 15 min antes (lancha na água, marinheiro não desce); cliente combina com o mercado pelo WhatsApp
  // cliente4 recusado pela Meta 19/12 (parâmetro no fim do texto não é permitido)
  merc_contato_cliente5: {
    txt: {
      pt_BR: "Olá, {{1}}! Seu pedido no {{2}} para o passeio na {{3}} em {{4}} será entregue a você no local de embarque ({{5}}). Chegue 15 minutos antes do horário do passeio para receber: o marinheiro te aguarda na lancha. Chegar em cima da hora atrasa o seu passeio. O WhatsApp deles é {{6}}: combine o encontro por lá e avise quando chegar.",
      en: "Hi {{1}}! Your order with {{2}} for your tour on {{3}} on {{4}} will be handed to you at the boarding point ({{5}}). Please arrive 15 minutes before the tour time to receive it: the skipper waits for you on the boat. Arriving at the last minute delays your tour. Their WhatsApp is {{6}}: arrange the meeting there and tell them when you arrive.",
      es: "¡Hola, {{1}}! Tu pedido en {{2}} para el paseo en {{3}} el {{4}} se te entrega en el lugar de embarque ({{5}}). Llega 15 minutos antes del horario del paseo para recibirlo: el marinero te espera en la lancha. Llegar justo a la hora atrasa tu paseo. Su WhatsApp es {{6}}: combina el encuentro por ahí y avisa cuando llegues.",
    },
    ex: { pt_BR: ["Ana", "Duo Market", "Miss Bardot", "20/12/2026", "Porto Veleiro", "(22) 99999-0000"], en: ["Ana", "Duo Market", "Miss Bardot", "20/12/2026", "Porto Veleiro", "+55 22 99999-0000"], es: ["Ana", "Duo Market", "Miss Bardot", "20/12/2026", "Porto Veleiro", "+55 22 99999-0000"] },
  },
  // Rodrigo 19/12 ("os clientes são meio esquecidos"): lembrete ao cliente na véspera à noite e ~2 h antes, só quando pediu no mercado
  merc_cliente_amanha: {
    txt: {
      pt_BR: "Olá, {{1}}! Lembrete do seu passeio de amanhã na {{2}}: o seu pedido do {{3}} será entregue a você no local de embarque ({{4}}). Chegue até {{5}}, 15 minutos antes do passeio, para receber com calma. O marinheiro te aguarda na lancha.",
      en: "Hi {{1}}! Reminder for your tour tomorrow on {{2}}: your {{3}} order will be handed to you at the boarding point ({{4}}). Please arrive by {{5}}, 15 minutes before the tour, to receive it calmly. The skipper waits for you on the boat.",
      es: "¡Hola, {{1}}! Recordatorio de tu paseo de mañana en {{2}}: tu pedido de {{3}} se te entrega en el lugar de embarque ({{4}}). Llega antes de las {{5}}, 15 minutos antes del paseo, para recibirlo con calma. El marinero te espera en la lancha.",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "Duo Market", "Porto Veleiro", "9h45"], en: ["Ana", "Miss Bardot", "Duo Market", "Porto Veleiro", "9:45 am"], es: ["Ana", "Miss Bardot", "Duo Market", "Porto Veleiro", "9:45"] },
  },
  merc_cliente_hoje: {
    txt: {
      pt_BR: "Olá, {{1}}! Hoje tem passeio com o seu pedido do {{2}}. Chegue ao local de embarque ({{3}}) até {{4}} para receber: não se atrase, o marinheiro te aguarda na lancha.",
      en: "Hi {{1}}! Tour day today, with your {{2}} order. Please be at the boarding point ({{3}}) by {{4}} to receive it: don't be late, the skipper waits for you on the boat.",
      es: "¡Hola, {{1}}! Hoy hay paseo con tu pedido de {{2}}. Llega al lugar de embarque ({{3}}) antes de las {{4}} para recibirlo: no te atrases, el marinero te espera en la lancha.",
    },
    ex: { pt_BR: ["Ana", "Duo Market", "Porto Veleiro", "9h45"], en: ["Ana", "Duo Market", "Porto Veleiro", "9:45 am"], es: ["Ana", "Duo Market", "Porto Veleiro", "9:45"] },
  },
  foto_urgente_aceito: {
    txt: {
      pt_BR: "Olá, {{1}}! {{2}} pode ir no seu passeio na {{3}} hoje. Para garantir, pague {{4}} por Pix até {{5}} pelo link abaixo.",
      en: "Hi {{1}}! {{2}} can join your tour on {{3}} today. To secure it, pay {{4}} by Pix by {{5}} using the link below.",
      es: "¡Hola, {{1}}! {{2}} puede ir en tu paseo en {{3}} hoy. Para asegurarlo, paga {{4}} por Pix hasta las {{5}} con el enlace de abajo.",
    },
    ex: { pt_BR: ["Ana", "MIDVERSA TEAM", "Miss Bardot", "R$ 330", "15h30"], en: ["Ana", "MIDVERSA TEAM", "Miss Bardot", "R$ 330", "3:30pm"], es: ["Ana", "MIDVERSA TEAM", "Miss Bardot", "R$ 330", "15h30"] },
    botao: { texto: { pt_BR: "Pagar agora", en: "Pay now", es: "Pagar ahora" }, url: `${SITE}/pagar/?{{1}}`, ex: `${SITE}/pagar/?p=123&k=3f2b6c1e8d4a4b7e` },
  },
};

// parâmetro sem quebra de linha, tab nem 4+ espaços seguidos (a Meta recusa)
const limpa = (t: unknown) => String(t || "-").replace(/\s*\n+\s*/g, " ").replace(/\t/g, " ").replace(/ {4,}/g, "   ");
export function criarWa(db: SupabaseClient) {
  let key: string | null = null, lista: any[] | null = null, criou = false;
  const chave = async () => {
    if (key !== null) return key;
    const env = Deno.env.get("D360_API_KEY") || "";
    key = env || String((await db.from("segredos_app").select("valor").eq("nome", "D360_API_KEY").maybeSingle()).data?.valor || "");
    return key;
  };
  const modelos = async () => {
    if (lista) return lista;
    const k = await chave(); if (!k) return null;
    const r = await fetch(`${D360}/v1/configs/templates?limit=1000`, { headers: { "D360-API-KEY": k } });
    if (!r.ok) { console.error("wa_foto modelos", r.status); return null; }
    const j = await r.json().catch(() => ({}));
    lista = (j.waba_templates || j.data || []) as any[];
    return lista;
  };
  // cria os que faltam (1 tentativa a cada 24 h)
  const garantir = async () => {
    if (criou) return; criou = true;
    const ts = await modelos(); if (!ts) return;
    const cfg = (await db.from("resgate_config").select("foto_modelo_em").eq("id", 1).maybeSingle()).data;
    if (cfg?.foto_modelo_em && Date.parse(cfg.foto_modelo_em) > Date.now() - 864e5) return;
    await db.from("resgate_config").update({ foto_modelo_em: new Date().toISOString() }).eq("id", 1);
    const k = await chave();
    for (const [nome, m] of Object.entries(MODELOS)) for (const lc of Object.keys(m.txt)) {
      if (ts.some(t => t?.name === nome && String(t.language) === lc)) continue;
      const comp: any[] = [{ type: "BODY", text: m.txt[lc], example: { body_text: [m.ex[lc]] } }];
      if (m.botao) comp.push({ type: "BUTTONS", buttons: [{ type: "URL", text: m.botao.texto[lc] || m.botao.texto.pt_BR, url: m.botao.url, ...(m.botao.ex ? { example: [m.botao.ex] } : {}) }] });
      const c = await fetch(`${D360}/v1/configs/templates`, { method: "POST", headers: { "D360-API-KEY": k, "content-type": "application/json" },
        body: JSON.stringify({ name: nome, category: "UTILITY", language: lc, components: comp }) });
      console.log("wa_foto modelo criado", nome, lc, c.status, c.ok ? "" : (await c.text()).slice(0, 300));
    }
  };
  const aprovado = async (nome: string, lc: string) => {
    await garantir().catch(e => console.error("wa_foto garantir", e));
    const ts = await modelos();
    return !!ts?.some(t => t?.name === nome && String(t.language) === lc && String(t.status).toLowerCase() === "approved" && String(t.category).toUpperCase() === "UTILITY");
  };
  // manda o modelo; devolve "ok" | motivo (sem_numero, sem_chave, sem_modelo, falhou). Parâmetros sem quebra de linha (a Meta recusa).
  const enviar = async (para: unknown, nome: string, l: string, pars: string[], urlVar?: string, lim = 300) => {
    const to = waNum(para); if (!to) return "sem_numero";
    if (!(await chave())) return "sem_chave";
    const lc = LC[l] || "pt_BR";
    const usa = MODELOS[nome].txt[lc] ? lc : "pt_BR";
    if (!(await aprovado(nome, usa))) return "sem_modelo";
    const comp: any[] = [{ type: "body", parameters: pars.map(t => ({ type: "text", text: limpa(t).slice(0, lim) })) }];
    if (urlVar) comp.push({ type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: urlVar }] });
    const r = await fetch(`${D360}/messages`, { method: "POST", headers: { "D360-API-KEY": key!, "content-type": "application/json" },
      body: JSON.stringify({ messaging_product: "whatsapp", recipient_type: "individual", to, type: "template", template: { name: nome, language: { code: usa }, components: comp } }) });
    if (!r.ok) { console.error("wa_foto falhou", nome, r.status, (await r.text()).slice(0, 300)); return "falhou"; }
    return "ok";
  };
  // tamanho do texto final do modelo com os parâmetros (limite da Meta: 1024)
  const tamanho = (nome: string, lc: string, pars: string[]) => (MODELOS[nome]?.txt[lc] || MODELOS[nome]?.txt.pt_BR || "").replace(/\{\{(\d+)\}\}/g, (_: string, i: string) => limpa(pars[+i - 1])).length;
  return { enviar, garantir, aprovado, tamanho };
}
