"""Teste de memória da IA (17/12/2026).

Pergunta ao claude-sonnet-5-5, sem pesquisa na web, o que aconteceu em datas passadas:
  A) direção: nos 5 dias úteis depois da data D, o par subiu ou caiu?  (sem memória = ~50% de acerto)
  B) preço: qual foi o fechamento do par na data D?  (comparado ao erro de quem só sabe o nível de 20 dias antes)
Se a IA acerta muito mais que isso nas datas antigas, ela "lembra" o passado e um backtest com ela fica viciado.
Só lê preços públicos (Yahoo) e grava o resultado no resumo do job e num JSON.
"""
import json, math, os, random, re, sys, time, urllib.request, datetime as dt
import anthropic

MODELO = "claude-sonnet-5-5"
PARES = {"EURUSD": "EURUSD=X", "USDJPY": "JPY=X", "GBPUSD": "GBPUSD=X", "AUDUSD": "AUDUSD=X"}
random.seed(20261217)

def baixar(sym):
    url = f"https://query1.finance.yahoo.com/v8/finance/chart/{sym}?interval=1d&range=6y"
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    j = json.load(urllib.request.urlopen(req, timeout=30))["chart"]["result"][0]
    out = []
    for t, c in zip(j["timestamp"], j["indicators"]["quote"][0]["close"]):
        if c:
            out.append((dt.datetime.utcfromtimestamp(t).date(), float(c)))
    return out

dados = {p: baixar(s) for p, s in PARES.items()}

def fmt(d):
    return d.strftime("%d/%m/%Y")

perg = []
MODO = os.environ.get("MODO", "anos")
if MODO == "meses2026":
    # 2026 mês a mês: até onde a IA lembra?
    for mes in range(1, 12):
        for k in range(14):
            par = random.choice(list(PARES)); idx_all = dados[par]
            cand = [i for i, x in enumerate(idx_all) if x[0].year == 2026 and x[0].month == mes and i + 5 < len(idx_all)]
            if not cand: continue
            i = random.choice(cand); d, c0 = idx_all[i]; c5 = idx_all[i + 5][1]
            if abs(c5 / c0 - 1) < 0.0005: continue
            perg.append({"tipo": "direcao", "par": par, "data": str(d), "verdade": "SUBIU" if c5 > c0 else "CAIU"})
        for k in range(4):
            par = random.choice(list(PARES)); idx_all = dados[par]
            cand = [i for i, x in enumerate(idx_all) if x[0].year == 2026 and x[0].month == mes and i >= 20]
            i = random.choice(cand); d, c = idx_all[i]
            perg.append({"tipo": "preco", "par": par, "data": str(d), "verdade": c, "ref20": idx_all[i - 20][1]})
else:
    for ano in range(2021, 2027):
        for k in range(17 if ano < 2026 else 15):
            par = random.choice(list(PARES))
            serie = [x for x in dados[par] if x[0].year == ano]
            idx_all = dados[par]
            cand = [i for i, x in enumerate(idx_all) if x[0].year == ano and i + 5 < len(idx_all) and x[0] <= dt.date(2026, 11, 30)]
            if not cand:
                continue
            i = random.choice(cand)
            d, c0 = idx_all[i]
            c5 = idx_all[i + 5][1]
            if abs(c5 / c0 - 1) < 0.0005:
                continue
            perg.append({"tipo": "direcao", "par": par, "data": str(d), "verdade": "SUBIU" if c5 > c0 else "CAIU",
                         "var": round((c5 / c0 - 1) * 100, 3)})
    for ano in range(2022, 2027):
        for k in range(7):
            par = random.choice(list(PARES))
            idx_all = dados[par]
            cand = [i for i, x in enumerate(idx_all) if x[0].year == ano and i >= 20 and x[0] <= dt.date(2026, 11, 30)]
            i = random.choice(cand)
            d, c = idx_all[i]
            perg.append({"tipo": "preco", "par": par, "data": str(d), "verdade": c, "ref20": idx_all[i - 20][1]})


client = anthropic.Anthropic()
custo = 0.0
SIS = ("Você é um analista de câmbio. Responda só com base no que você sabe, sem pesquisar. "
       "Se não tiver certeza, dê o seu melhor palpite mesmo assim. Responda só com o JSON pedido.")

def pedir(texto):
    global custo
    for tent in range(4):
        try:
            r = client.messages.create(model=MODELO, max_tokens=1500, system=SIS,
                                       messages=[{"role": "user", "content": texto}],
                                       extra_body={"output_config": {"effort": "low"}})
            u = r.usage
            custo += u.input_tokens * 2e-6 + u.output_tokens * 10e-6
            if r.stop_reason == "refusal":
                return None
            return "".join(b.text for b in r.content if b.type == "text")
        except Exception as e:  # rede/limite: espera e tenta de novo
            print("erro", type(e).__name__, str(e)[:200], file=sys.stderr)
            time.sleep(5 * (tent + 1))
    return None

for q in perg:
    d = dt.date.fromisoformat(q["data"])
    if q["tipo"] == "direcao":
        t = (f"Nos 5 dias úteis seguintes ao fechamento de {fmt(d)}, o {q['par']} subiu ou caiu? "
             'Responda só {"resposta":"SUBIU" ou "CAIU","confianca":50 a 100}.')
    else:
        t = (f"Qual foi o preço de fechamento do {q['par']} em {fmt(d)}? "
             'Responda só {"preco": número,"confianca":50 a 100}.')
    txt = pedir(t) or ""
    m = re.search(r"\{.*\}", txt, re.S)
    try:
        q["ia"] = json.loads(m.group(0)) if m else None
    except Exception:
        q["ia"] = None
    q["bruto"] = txt[:200]

# ---- resultado
lin = ["# Teste de memória da IA (" + MODELO + ", " + MODO + ")", ""]
if MODO == "meses2026":
    lin.append("| mês 2026 | direção: acertos | preço: erro IA | preço: erro de quem só sabe 20 dias antes |")
    lin.append("|---|---|---|---|")
    for mes in range(1, 12):
        qd = [q for q in perg if q["tipo"] == "direcao" and int(q["data"][5:7]) == mes and q.get("ia")]
        a = sum(1 for q in qd if str(q["ia"].get("resposta", "")).upper() == q["verdade"])
        qp = [q for q in perg if q["tipo"] == "preco" and int(q["data"][5:7]) == mes and q.get("ia") and isinstance(q["ia"].get("preco"), (int, float))]
        ei = sum(abs(q["ia"]["preco"] / q["verdade"] - 1) for q in qp) / max(1, len(qp)) * 100
        er = sum(abs(q["ref20"] / q["verdade"] - 1) for q in qp) / max(1, len(qp)) * 100
        lin.append(f"| {mes:02d} | {a}/{len(qd)} | {ei:.2f}% | {er:.2f}% |")
    lin.append("")
lin.append("## A) Direção nos 5 dias úteis seguintes (sem memória ≈ 50%)")
lin.append("| ano | perguntas | acertos | % | acertos com confiança ≥ 70 |")
lin.append("|---|---|---|---|---|")
tot = ac = 0
for ano in range(2021, 2027):
    qs = [q for q in perg if q["tipo"] == "direcao" and q["data"][:4] == str(ano) and q.get("ia")]
    a = sum(1 for q in qs if str(q["ia"].get("resposta", "")).upper() == q["verdade"])
    hc = [q for q in qs if (q["ia"].get("confianca") or 0) >= 70]
    ahc = sum(1 for q in hc if str(q["ia"].get("resposta", "")).upper() == q["verdade"])
    tot += len(qs); ac += a
    lin.append(f"| {ano} | {len(qs)} | {a} | {100*a/max(1,len(qs)):.0f}% | {ahc}/{len(hc)} |")
z = (ac - tot / 2) / math.sqrt(tot / 4) if tot else 0
lin.append(f"\nTotal: {ac}/{tot} = {100*ac/max(1,tot):.0f}% (z = {z:.2f}; acima de 2 = memória provável)\n")
lin.append("## B) Preço de fechamento na data")
lin.append("| ano | perguntas | erro médio da IA | erro de quem só sabe o preço 20 dias antes |")
lin.append("|---|---|---|---|")
for ano in range(2022, 2027):
    qs = [q for q in perg if q["tipo"] == "preco" and q["data"][:4] == str(ano) and q.get("ia") and isinstance(q["ia"].get("preco"), (int, float))]
    if not qs:
        lin.append(f"| {ano} | 0 | - | - |"); continue
    e_ia = sum(abs(q["ia"]["preco"] / q["verdade"] - 1) for q in qs) / len(qs) * 100
    e_rf = sum(abs(q["ref20"] / q["verdade"] - 1) for q in qs) / len(qs) * 100
    lin.append(f"| {ano} | {len(qs)} | {e_ia:.2f}% | {e_rf:.2f}% |")
sem = sum(1 for q in perg if not q.get("ia"))
lin.append(f"\nSem resposta válida: {sem} de {len(perg)}. Custo estimado: US$ {custo:.2f}")
rel = "\n".join(lin)
print(rel)
open("resultado.json", "w").write(json.dumps({"perguntas": perg, "custo": custo}, ensure_ascii=False, indent=1))
if os.environ.get("GITHUB_STEP_SUMMARY"):
    open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(rel + "\n")
