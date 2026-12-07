import os, json, cairosvg, sys, shutil
R = sys.argv[1]            # brand dir
APP = sys.argv[2]          # Assets.xcassets dir
for d in ("icon/layers","icon/AppIcon.icon/Assets","icon/png","mark","wordmark","directions"):
    os.makedirs(f"{R}/{d}", exist_ok=True)

C = dict(night1="#2C5CF0", night2="#0E1C5A", dawn1="#FFD98A", dawn2="#FF8A3D", dawnSolid="#FFA24A",
         paper="#F6F4EF", ink="#121416", inkDark="#F3F1EC", accent="#1F4FD8", accentDark="#7EA2FF")

LINES = [(232,300,560),(232,474,560),(232,648,236)]
SUN = "M548,724 A122,122 0 0 1 792,724 Z"
def lines_svg(fill, op=(1,1,1)):
    return "".join(f'<rect x="{x}" y="{y}" width="{w}" height="76" rx="38" fill="{fill}" fill-opacity="{o}"/>' for (x,y,w),o in zip(LINES,op))
def doc(body, defs="", w=1024, h=1024, vb=None):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{vb or f"0 0 {w} {h}"}">' + (f"<defs>{defs}</defs>" if defs else "") + body + "</svg>\n"
def grad(i,a,b): return f'<linearGradient id="{i}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>'
def png(s, p, size=1024, h=None):
    cairosvg.svg2png(bytestring=s.encode(), write_to=p, output_width=size, output_height=h or size)
def w(p, s): open(p,"w").write(s)

# --- Icon Composer layers (no background, no effects, numbered back->front)
w(f"{R}/icon/layers/1_lines.svg", doc(lines_svg(C["paper"])))
w(f"{R}/icon/layers/2_sun.svg", doc(f'<path d="{SUN}" fill="{C["dawnSolid"]}"/>'))
for f in ("1_lines.svg","2_sun.svg"):
    shutil.copy(f"{R}/icon/layers/{f}", f"{R}/icon/AppIcon.icon/Assets/{f}")
def srgb(h):
    h=h.lstrip("#"); return "srgb:" + ",".join(f"{int(h[i:i+2],16)/255:.5f}" for i in (0,2,4)) + ",1.00000"
icon = {
  "fill": {"automatic-gradient": srgb(C["accent"])},
  "fill-specializations": [{"appearance": "dark", "value": {"automatic-gradient": srgb("#10131C")}}],
  "groups": [
    {"name": "Sun", "layers": [{"name": "2_sun", "image-name": "2_sun.svg", "glass": True}],
     "shadow": {"kind": "layer-color", "opacity": 0.5}, "translucency": {"enabled": True, "value": 0.2}, "specular": True},
    {"name": "Lines", "layers": [{"name": "1_lines", "image-name": "1_lines.svg", "glass": True}],
     "shadow": {"kind": "neutral", "opacity": 0.5}, "translucency": {"enabled": True, "value": 0.4}, "specular": True}
  ],
  "supported-platforms": {"squares": "shared"}
}
w(f"{R}/icon/AppIcon.icon/icon.json", json.dumps(icon, indent=2))

# --- Flattened PNG variants (also used by the asset-catalog fallback)
def flat(bg1,bg2,line,sunfill,lineop=(1,1,1),clip=False,transparent=False):
    defs = grad("bg",bg1,bg2) + grad("s",*sunfill) if isinstance(sunfill,tuple) else grad("bg",bg1,bg2)
    sun = "url(#s)" if isinstance(sunfill,tuple) else sunfill
    body = ("" if transparent else '<rect width="1024" height="1024" fill="url(#bg)"/>') + lines_svg(line,lineop) + f'<path d="{SUN}" fill="{sun}"/>'
    if clip:
        defs += '<clipPath id="sq"><rect width="1024" height="1024" rx="230"/></clipPath>'; body = f'<g clip-path="url(#sq)">{body}</g>'
    return doc(body, defs)
V = {
 "light":  (C["night1"],C["night2"],C["paper"],(C["dawn1"],C["dawn2"]),(1,1,1)),
 "dark":   ("#161A24","#000000","#C9CDD3",("#FFC766","#FF7A2E"),(1,1,1)),
 "tinted": ("#2A2A2A","#000000","#FFFFFF",("#FFFFFF","#FFFFFF"),(.62,.62,.62)),
}
for k,(a,b,l,s,o) in V.items():
    png(flat(a,b,l,s,o), f"{R}/icon/png/AppIcon-1024-{k}.png")
    png(flat(a,b,l,s,o,clip=True), f"{R}/icon/png/preview-{k}.png", 512)
w(f"{R}/icon/png/AppIcon-light-flat.svg", flat(*V["light"][:4]))

# --- Small mark (widgets, launch, in-app). Same geometry cropped to the glyph.
VB = "212 280 600 464"
def mark(line, sun): return doc(lines_svg(line) + f'<path d="{SUN}" fill="{sun}"/>', w=600, h=464, vb=VB)
w(f"{R}/mark/mark-light.svg", mark(C["ink"], C["dawn2"]))
w(f"{R}/mark/mark-dark.svg",  mark(C["inkDark"], C["dawnSolid"]))
w(f"{R}/mark/mark-template.svg", mark("#000000", "#000000"))
for k in ("light","dark"):
    png(open(f"{R}/mark/mark-{k}.svg").read(), f"{R}/mark/mark-{k}@3x.png", 300, 232)

# --- Wordmark: custom monoline lowercase "lumen" + rising-sun full stop
SW = 18
LET = ("M9,9 V141 "                                        # l
       "M50,59 V106 A35,35 0 0 0 120,106 V59 M120,59 V141 " # u
       "M162,141 V59 M162,94 A35,35 0 0 1 232,94 V141 M232,94 A35,35 0 0 1 302,94 V141 "  # m
       "M331,100 H413 A41,41 0 1 0 401,129 "                # e
       "M446,141 V59 M446,94 A35,35 0 0 1 516,94 V141")      # n
def wordmark(ink, sun):
    return doc(f'<path d="{LET}" fill="none" stroke="{ink}" stroke-width="{SW}" stroke-linecap="round" stroke-linejoin="round"/>'
               f'<path d="M538,150 A26,26 0 0 1 590,150 Z" fill="{sun}"/>', w=608, h=168, vb="-9 -9 608 168")
w(f"{R}/wordmark/wordmark-light.svg", wordmark(C["ink"], C["dawn2"]))
w(f"{R}/wordmark/wordmark-dark.svg", wordmark(C["inkDark"], C["dawnSolid"]))
for k,bg in (("light",C["paper"]),("dark","#000000")):
    s = open(f"{R}/wordmark/wordmark-{k}.svg").read()
    png(s, f"{R}/wordmark/wordmark-{k}@3x.png", 1216, 336)

# --- Lockup (mark + wordmark) preview
def lockup(bg, line, ink, sun):
    m = lines_svg(line) + f'<path d="{SUN}" fill="{sun}"/>'
    word = f'<g transform="translate(460 193) scale(1.42)"><path d="{LET}" fill="none" stroke="{ink}" stroke-width="{SW}" stroke-linecap="round" stroke-linejoin="round"/><path d="M538,150 A26,26 0 0 1 590,150 Z" fill="{sun}"/></g>'
    return doc(f'<rect width="1440" height="600" fill="{bg}"/><g transform="translate(4 44) scale(0.5)">{m}</g>{word}', w=1440, h=600)
png(lockup(C["paper"], C["ink"], C["ink"], C["dawn2"]), f"{R}/wordmark/lockup-light.png", 1440, 600)
png(lockup("#000000", C["inkDark"], C["inkDark"], C["dawnSolid"]), f"{R}/wordmark/lockup-dark.png", 1440, 600)

# --- Asset catalog: AppIcon fallback, LaunchMark, BrandMark, Wordmark, colours
def cj(p, obj): os.makedirs(p, exist_ok=True); w(f"{p}/Contents.json", json.dumps(obj, indent=2))
info = {"author":"xcode","version":1}
cj(APP, {"info":info})
ai = f"{APP}/AppIcon.appiconset"; cj(ai, {"images":[
  {"filename":"AppIcon-1024-light.png","idiom":"universal","platform":"ios","size":"1024x1024"},
  {"appearances":[{"appearance":"luminosity","value":"dark"}],"filename":"AppIcon-1024-dark.png","idiom":"universal","platform":"ios","size":"1024x1024"},
  {"appearances":[{"appearance":"luminosity","value":"tinted"}],"filename":"AppIcon-1024-tinted.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":info})
for k in ("light","dark","tinted"): shutil.copy(f"{R}/icon/png/AppIcon-1024-{k}.png", ai)
def svgset(name, light, dark=None, template=False):
    p = f"{APP}/{name}.imageset"; imgs=[{"filename":os.path.basename(light),"idiom":"universal"}]
    shutil.copy(light,p) if os.path.isdir(p) else (os.makedirs(p), shutil.copy(light,p))
    if dark:
        shutil.copy(dark,p); imgs.append({"appearances":[{"appearance":"luminosity","value":"dark"}],"filename":os.path.basename(dark),"idiom":"universal"})
    props={"preserves-vector-representation":True}
    if template: props["template-rendering-intent"]="template"
    cj(p, {"images":imgs,"info":info,"properties":props})
svgset("LaunchMark", f"{R}/mark/mark-light.svg", f"{R}/mark/mark-dark.svg")
svgset("BrandMark", f"{R}/mark/mark-light.svg", f"{R}/mark/mark-dark.svg")
svgset("BrandMarkTemplate", f"{R}/mark/mark-template.svg", template=True)
svgset("Wordmark", f"{R}/wordmark/wordmark-light.svg", f"{R}/wordmark/wordmark-dark.svg")
def comp(h):
    h=h.lstrip("#"); return {"red":f"0x{h[0:2]}","green":f"0x{h[2:4]}","blue":f"0x{h[4:6]}","alpha":"1.000"}
def colorset(name, light, dark):
    cj(f"{APP}/{name}.colorset", {"colors":[{"color":{"color-space":"srgb","components":comp(light)},"idiom":"universal"},
       {"appearances":[{"appearance":"luminosity","value":"dark"}],"color":{"color-space":"srgb","components":comp(dark)},"idiom":"universal"}],"info":info})
colorset("LaunchBackground", C["paper"], "#000000")
colorset("BrandDawn", C["dawn2"], C["dawnSolid"])
colorset("BrandNight", C["night2"], C["night1"])
colorset("AccentColor", C["accent"], C["accentDark"])
print("ok")
