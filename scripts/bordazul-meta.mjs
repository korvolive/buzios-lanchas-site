/* Prévia de link do Bordazul (2026-12-17, caso Leticia: o cartão do WhatsApp de bordazul.com.br/buzios/lancha/... mostrava
   "| Búzios Lanchas" e www.lanchaembuzios.com.br, porque o robô da prévia não roda o marca.js).
   Para cada página gerada pelo prerender (início e lanchas, pt/en/es), grava uma cópia em bordazul/buzios/<caminho>/index.html
   com o título, a descrição e as etiquetas og:/twitter: do Bordazul. O corpo da página fica igual (o marca.js troca a marca na visita).
   O canonical continua no lanchaembuzios.com.br (mesmo conteúdo; o Google não vê página duplicada).
   O .htaccess (scripts/htaccess.sh) entrega essa cópia em bordazul.com.br/buzios/... quando ela existe. */
export const BZ_DOM = "https://www.bordazul.com.br";
export const BZ_BASE = "/buzios";

/* trocas do marca.js ("a Búzios Lanchas" vira "o Bordazul"), mais o "la" do espanhol */
const R = [
  [/\bda Búzios Lanchas/g, "do Bordazul"], [/\bDa Búzios Lanchas/g, "Do Bordazul"],
  [/\bna Búzios Lanchas/g, "no Bordazul"], [/\bNa Búzios Lanchas/g, "No Bordazul"],
  [/\bpela Búzios Lanchas/g, "pelo Bordazul"], [/\bPela Búzios Lanchas/g, "Pelo Bordazul"],
  [/à Búzios Lanchas/g, "ao Bordazul"], [/À Búzios Lanchas/g, "Ao Bordazul"],
  [/\bla Búzios Lanchas/g, "Bordazul"], /* espanhol: "con la Búzios Lanchas" vira "con Bordazul" */
  [/(^|[\s(“"'>])a Búzios Lanchas/g, "$1o Bordazul"], [/(^|[\s(“"'>])A Búzios Lanchas/g, "$1O Bordazul"],
  [/BÚZIOS LANCHAS/g, "BORDAZUL"], [/Búzios Lanchas/g, "Bordazul"], [/Buzios Lanchas/g, "Bordazul"],
  [/(www\.)?lanchaembuzios\.com\.br/g, "bordazul.com.br"],
];
export function troca(s) {
  for (const [a, b] of R) s = s.replace(a, b);
  return s;
}

/* url = caminho da página no site de Búzios ("/", "/en/lancha/gratidao-xx/") */
export function paraBordazul(html, url) {
  const i = html.indexOf("</head>");
  if (i < 0) throw new Error(`${url}: sem </head>`);
  let head = html.slice(0, i);
  const bzUrl = BZ_DOM + BZ_BASE + url;
  head = head.replace(/<title>([^<]*)<\/title>/, (m, t) => `<title>${troca(t)}</title>`);
  head = head.replace(/<meta\b[^>]*>/g, tag => {
    const k = (tag.match(/\b(?:property|name)="([^"]+)"/) || [])[1];
    if (!k) return tag;
    if (k === "og:url") return tag.replace(/\bcontent="[^"]*"/, `content="${bzUrl}"`);
    if (k === "description" || k === "og:site_name" || k === "og:title" || k === "og:description" || /^twitter:(title|description)$/.test(k))
      return tag.replace(/\bcontent="([^"]*)"/, (m, v) => `content="${troca(v)}"`);
    return tag;
  });
  return head + html.slice(i);
}
