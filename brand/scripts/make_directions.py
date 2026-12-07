import os, json, cairosvg, sys
OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
S = 1024

def svg(body, defs="", size=S, vb=None):
    vb = vb or f"0 0 {size} {size}"
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="{vb}"><defs>{defs}</defs>{body}</svg>'

def lin(id_, c1, c2, x1=0, y1=0, x2=0, y2=1):
    return f'<linearGradient id="{id_}" x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}"><stop offset="0" stop-color="{c1}"/><stop offset="1" stop-color="{c2}"/></linearGradient>'

# squircle-ish mask for previews only (system applies real mask)
def masked(inner, defs, bgfill):
    clip = '<clipPath id="sq"><rect x="0" y="0" width="1024" height="1024" rx="230"/></clipPath>'
    return svg(f'<g clip-path="url(#sq)"><rect width="1024" height="1024" fill="{bgfill}"/>{inner}</g>', defs + clip)

# ---------- Direction A: Daybreak ----------
A = {
 "light": dict(bg=("#2C5CF0", "#0E1C5A"), sun=("#FFD98A", "#FF8A3D"), line="#F6F4EF"),
 "dark":  dict(bg=("#10131C", "#000000"), sun=("#FFC766", "#FF7A2E"), line="#C9CDD3"),
 "tinted":dict(bg=("#1A1A1A", "#000000"), sun=("#FFFFFF", "#E6E6E6"), line="#FFFFFF"),
}
SUN = "M292,482 A220,220 0 0 1 732,482 Z"
LINES = [(292, 522, 440, 1.0), (362, 614, 300, .72), (437, 706, 150, .46)]
def a_sun(c, gid="gs"):
    return f'<path d="{SUN}" fill="url(#{gid})"/>', lin(gid, *c["sun"])
def a_lines(c):
    return "".join(f'<rect x="{x}" y="{y}" width="{w}" height="56" rx="28" fill="{c["line"]}" fill-opacity="{o}"/>' for x, y, w, o in LINES)
def dirA(mode):
    c = A[mode]; s, d = a_sun(c)
    return masked(s + a_lines(c), d + lin("bg", *c["bg"]), "url(#bg)")

# ---------- Direction B: Mid-swipe ----------
def dirB(mode="light"):
    bg = ("#138A90", "#073A3E") if mode == "light" else ("#0C1A1B", "#000000")
    paper = "#F6F4EF" if mode == "light" else "#D9DCDF"
    inner = (
      '<g transform="rotate(-11 470 520)"><rect x="290" y="270" width="360" height="500" rx="64" fill="#FFFFFF" fill-opacity=".26"/></g>'
      '<g transform="rotate(8 560 500)"><rect x="380" y="250" width="360" height="500" rx="64" fill="' + paper + '"/>'
      '<rect x="424" y="294" width="272" height="196" rx="34" fill="url(#ph)"/>'
      '<rect x="424" y="530" width="272" height="40" rx="20" fill="#121416" fill-opacity=".85"/>'
      '<rect x="424" y="600" width="190" height="40" rx="20" fill="#121416" fill-opacity=".40"/>'
      '<circle cx="676" cy="680" r="22" fill="#FFB547"/></g>')
    return masked(inner, lin("bg", *bg) + lin("ph", "#4FC7CE", "#0F6E74"), "url(#bg)")

# ---------- Direction C: Hinge ----------
def dirC(mode="light"):
    bg = "#F6F4EF" if mode == "light" else "#000000"
    ink = "#121416" if mode == "light" else "#F3F1EC"
    inner = (f'<path d="M490,252 A260,260 0 0 0 490,772 Z" fill="{ink}"/>'
             '<path d="M534,252 A260,260 0 0 1 534,772 Z" fill="url(#hc)"/>')
    return masked(inner, lin("hc", "#4E7BFF", "#1F4FD8"), bg)

def png(svgtxt, path, size=1024):
    cairosvg.svg2png(bytestring=svgtxt.encode(), write_to=path, output_width=size, output_height=size)

P = os.path.join(OUT, "previews"); os.makedirs(P, exist_ok=True)
for m in ("light", "dark", "tinted"):
    png(dirA(m), f"{P}/A-daybreak-{m}.png")
for m in ("light", "dark"):
    png(dirB(m), f"{P}/B-swipe-{m}.png"); png(dirC(m), f"{P}/C-hinge-{m}.png")
# small size tests
for name, fn in (("A", dirA("light")), ("B", dirB()), ("C", dirC())):
    for sz in (40, 60, 120):
        png(fn, f"{P}/{name}-{sz}.png", sz)
