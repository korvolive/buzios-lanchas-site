"""Proporção (largura / altura) das fotos da galeria (2026-12-05).
Pedido do dono: na página da lancha, a foto aparece inteira e preenchendo o quadro, como no card da página inicial
(a Gratidão XX, foto deitada, saía cortada no quadro em pé do celular). O quadro da galeria passa a seguir a proporção de
cada foto (com limites, ver quadro() no index.html). Aqui, na publicação, lemos o tamanho de cada foto para a página já
nascer com o quadro certo, sem pular quando a foto carrega. Só lê o cabeçalho da foto; não altera nenhuma foto nem o banco.
Uso: python3 -I proporcao.py <pasta img> <foto> ...   (foto = nome em img/ sem extensão ou URL do banco sem .jpg)
Saída: JSON {foto: proporção com 3 casas}; foto que falhar fica de fora (o site mede quando a foto carrega)."""
import io, json, os, sys, urllib.request
from PIL import Image

PASTA, FOTOS = sys.argv[1], sys.argv[2:]
PERMITIDO = "https://sqoperylsqcbcjpcrlnp.supabase.co/storage/v1/object/public/lanchas/"


def abre(f):
    if f.startswith(PERMITIDO):
        with urllib.request.urlopen(urllib.request.Request(f + ".jpg", headers={"User-Agent": "buzios-site-build"}), timeout=30) as r:
            return Image.open(io.BytesIO(r.read()))
    if f.replace("-", "").replace("_", "").isalnum():
        return Image.open(os.path.join(PASTA, f + ".jpg"))
    raise ValueError("foto fora do site e do banco")


saida = {}
for f in FOTOS:
    try:
        im = abre(f)
        w, h = im.size
        if (im.getexif() or {}).get(0x0112) in (5, 6, 7, 8):  # foto girada pelo EXIF: o navegador mostra em pé
            w, h = h, w
        if w > 0 and h > 0:
            saida[f] = round(w / h, 3)
    except Exception as e:
        print(f"proporção: {f}: {e}", file=sys.stderr)
print(json.dumps(saida))
