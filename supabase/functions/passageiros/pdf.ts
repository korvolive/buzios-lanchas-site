// Preenche o modelo da AAEB (lista de passageiros) com os dados do passeio (Rodrigo 30/12/2026).
// Coordenadas medidas no PDF original (A4, 595 x 842 pt, origem do pdf-lib embaixo à esquerda).
// Até 25 passageiros cabem na folha (linha 1 é o comandante); acima disso sai uma segunda folha igual, com a numeração seguindo.
import { PDFDocument, StandardFonts, rgb, type PDFFont } from "npm:pdf-lib@1.17.1";
import { MODELO_B64 } from "./modelo.ts";

export type Passageiro = { nome: string; doc?: string };
export type DadosLista = {
  embarcacao: string;     // nome da lancha
  data: string;           // AAAA-MM-DD
  saida: string;          // ex. "10h"
  telefone: string;       // telefone do grupo, já formatado
  comandante?: string;    // marinheiro do passeio (vazio = escrever à mão)
  comandanteDoc?: string; // CPF do comandante
  embarque?: string;      // local de embarque (rodapé discreto)
  passageiros: Passageiro[];
};

const H = 841.89;
const TOPO_L1 = 198.3, PASSO = 21.85, LINHAS = 26; // topo do texto da linha 1 e distância entre linhas (medido)
const X_NOME = 79.2, X_NOME_FIM = 397, X_DOC = 405, X_DOC_FIM = 553;
const AZUL = rgb(0.05, 0.15, 0.45);

const TROCA: Record<string, string> = { "Ł": "L", "ł": "l", "Ø": "O", "ø": "o", "ß": "ss", "Đ": "D", "đ": "d", "Ħ": "H", "ħ": "h", "ı": "i", "Œ": "OE", "œ": "oe", "Æ": "AE", "æ": "ae", "Þ": "Th", "þ": "th" };
const b64 = (s: string) => Uint8Array.from(atob(s), c => c.charCodeAt(0));
// a fonte padrão só tem o alfabeto latino básico: letra que ela não conhece perde o acento (ł -> l) ou vira "?"
function seguro(f: PDFFont, t: string) {
  let s = "";
  for (const ch of String(t || "").replace(/\s+/g, " ").trim()) {
    try { f.encodeText(ch); s += ch; } catch {
      const sem = TROCA[ch] ?? ch.normalize("NFD").replace(/[\u0300-\u036f]/g, "");
      try { f.encodeText(sem); s += sem; } catch { s += "?"; }
    }
  }
  return s;
}
// diminui a letra até caber na largura
function cabe(f: PDFFont, t: string, larg: number, max: number, min = 6.5) {
  let sz = max; while (sz > min && f.widthOfTextAtSize(t, sz) > larg) sz -= 0.25;
  return sz;
}
const baseLinha = (topo: number) => H - topo - 7.6; // topo do texto (pdfplumber) -> linha de base

export async function gerarPdf(d: DadosLista): Promise<Uint8Array> {
  const modelo = await PDFDocument.load(b64(MODELO_B64));
  const doc = await PDFDocument.create();
  const f = await doc.embedFont(StandardFonts.Helvetica), fb = await doc.embedFont(StandardFonts.HelveticaBold);
  const lista = (d.passageiros || []).filter(p => String(p.nome || "").trim());
  const folhas = Math.max(1, Math.ceil((lista.length + 1) / LINHAS));
  const total = lista.length + 1; // com o comandante
  const [dd, mm, aa] = [d.data.slice(8, 10), d.data.slice(5, 7), d.data.slice(0, 4)];

  for (let fl = 0; fl < folhas; fl++) {
    const [pg] = await doc.copyPages(modelo, [0]);
    doc.addPage(pg);
    const txt = (t: string, x: number, topo: number, sz = 10.5, fonte = f, larg = 0) => {
      const s = seguro(fonte, t); if (!s) return;
      const z = larg ? cabe(fonte, s, larg, sz) : sz;
      pg.drawText(s, { x, y: baseLinha(topo) + (sz - z) / 2, size: z, font: fonte, color: AZUL });
    };
    const branco = (x0: number, topo: number, x1: number, fundo: number, cor = rgb(1, 1, 1)) =>
      pg.drawRectangle({ x: x0, y: H - fundo, width: x1 - x0, height: fundo - topo, color: cor });
    const AZUL_L1 = rgb(220 / 255, 230 / 255, 241 / 255); // fundo da linha 1 do modelo

    // cabeçalho
    txt(d.embarcacao, 108, 129.4, 11, fb, 270);
    branco(419, 128, 516, 140); // apaga os tracinhos da data
    txt(`${dd} / ${mm} / ${aa}`, 420, 129.4, 11, fb);
    branco(186, 150, 212, 163); // apaga o "(    )"
    txt(d.telefone, 187, 152.1, 11, fb, 195);
    txt(d.saida, 472, 152.1, 11, fb, 80);
    if (folhas > 1) txt(`Folha ${fl + 1} de ${folhas}`, 470, 104, 9, f);

    // linhas: na primeira folha a linha 1 é o comandante
    for (let i = 0; i < LINHAS; i++) {
      const n = fl * LINHAS + i; // 0 = comandante
      const topo = TOPO_L1 + i * PASSO;
      if (fl > 0 && i === 0) branco(76, topo - 2, 143, topo + 11, AZUL_L1); // a folha 2 não tem comandante
      if (fl > 0) { branco(45, topo - 2, 70, topo + 11, i === 0 ? AZUL_L1 : undefined); txt(String(n + 1), n + 1 >= 100 ? 47 : 51.5, topo, 10.5, f); }
      if (n === 0) { if (d.comandante) txt(d.comandante, 145, topo, 10.5, f, X_NOME_FIM - 145); if (d.comandanteDoc) txt(d.comandanteDoc, X_DOC, topo, 10.5, f, X_DOC_FIM - X_DOC); continue; }
      const p = lista[n - 1]; if (!p) continue;
      txt(p.nome, X_NOME, topo, 10.5, f, X_NOME_FIM - X_NOME);
      if (p.doc) txt(p.doc, X_DOC, topo, 10.5, f, X_DOC_FIM - X_DOC);
    }
    // total a bordo (só na última folha) e local de embarque, discreto, no rodapé
    if (fl === folhas - 1) { branco(194, 774, 226, 786); txt(String(total), 200, 775.5, 11, fb); }
    if (d.embarque) txt(`Embarque: ${d.embarque}`, 45, 800, 8, f, 500);
  }
  doc.setTitle(`Lista de passageiros - ${d.embarcacao} - ${dd}/${mm}/${aa}`);
  doc.setAuthor("Búzios Lanchas");
  return await doc.save();
}
