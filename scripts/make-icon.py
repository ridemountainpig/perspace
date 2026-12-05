#!/usr/bin/env python3
"""Perspace icon, round 16: lighten and cool the brown of round 15, variant 9 (Apple earth tones).
The drawing, the folder (graphite gray), and the left and right desktops (systemOrange, systemPink) stay the same; only the middle desktop and window colors change:
- Cooler: mix systemBrown (#A2845E) toward systemGray (#8E8E93), turning the brown into a grayish milk-tea / taupe
- Lighter: then mix toward white
The "current desktop" outline ring uses the cooled but not yet lightened color, so it stays visible after lightening.
Laid out as 3×3: cooler from left to right, lighter from top to bottom; the top-left is the original variant 9.
The shipped icon is variant e-l45-c70. Usually run through scripts/render-icon.sh, which renders it
into Resources/icon-1024.png. Manual use: python3 scripts/make-icon.py <output-dir>"""
import sys, os

OUT = sys.argv[1] if len(sys.argv) > 1 else "."
_n = 0
def uid(p="g"):
    global _n
    _n += 1
    return f"{p}{_n}"

def mix(a, b, t):
    """Mix color a toward b by t (0–1)"""
    a, b = a.lstrip("#"), b.lstrip("#")
    ca = [int(a[i:i+2], 16) for i in (0, 2, 4)]
    cb = [int(b[i:i+2], 16) for i in (0, 2, 4)]
    return "#" + "".join(f"{round(x + (y - x) * t):02X}" for x, y in zip(ca, cb))

D = []
def G(*stops):
    """Top-to-bottom gradient; each stop is a color or a (color, opacity) pair"""
    i = uid()
    n = len(stops)
    s = ""
    for k, c in enumerate(stops):
        col, op = c if isinstance(c, tuple) else (c, 1)
        s += f'<stop offset="{k/(n-1):.2f}" stop-color="{col}" stop-opacity="{op}"/>'
    D.append(f'<linearGradient id="{i}" x1="0" y1="0" x2="0" y2="1">{s}</linearGradient>')
    return f"url(#{i})"

def finish(body, edge=".08"):
    global D
    out = f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs><clipPath id="m"><rect x="100" y="100" width="824" height="824" rx="185"/></clipPath>
<filter id="bs" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="14"/></filter>
<filter id="b12" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="12"/></filter>
<filter id="b24" x="-40%" y="-40%" width="180%" height="180%"><feGaussianBlur stdDeviation="24"/></filter>
<filter id="b70" x="-70%" y="-70%" width="240%" height="240%"><feGaussianBlur stdDeviation="70"/></filter>
{"".join(D)}</defs>
<rect x="100" y="112" width="824" height="824" rx="185" fill="#000" opacity=".20" filter="url(#bs)"/>
<g clip-path="url(#m)">{body}</g>
<rect x="101" y="101" width="822" height="822" rx="184" fill="none" stroke="#000" stroke-opacity="{edge}" stroke-width="2"/>
</svg>'''
    D = []
    return out


# The folder is always graphite gray (Flexoki base-600)
FOLDER = "#6F6E69"

BROWN, GRAY = "#A2845E", "#8E8E93"
COOL = [(0, "original"), (.40, "cooler"), (.70, "coolest")]
LIGHT = [(0, ""), (.25, "lighter"), (.45, "lightest")]

PALETTE_LIST = []
for lt, lname in LIGHT:
    for ct, cname in COOL:
        cooled = mix(BROWN, GRAY, ct)
        name = " ".join(n for n in (lname, cname) if n and not (lname and n == "original")) or "original"
        PALETTE_LIST.append((f"l{int(lt*100)}-c{int(ct*100)}", name,
                             dict(bg=("#FFFFFF", "#F2F2F7"), main=mix(cooled, "#FFFFFF", lt), ring=cooled,
                                  left="#FF9500", right="#FF2D55")))

# Transparency levels (the "glass" from round 11). body: windows and desktop thumbnails | card: white cards | glow: strength of the color glow underneath
LEVEL = dict(body=.56, card=.66, glow=.36)

PALETTES = [dict(c, key=k, name=n, folder=FOLDER, style="refine", fscale=1, **LEVEL) for k, n, c in PALETTE_LIST]

P = None

def rect(x, y, w, h, rx, fill, extra=""):
    return f'<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{rx:.1f}" fill="{fill}" {extra}/>'

def rim(x, y, w, h, rx, o=.7, sw=3):
    return rect(x + sw/2, y + sw/2, w - sw, h - sw, rx - sw/2, "none", f'stroke="#FFFFFF" stroke-opacity="{o}" stroke-width="{sw}"')

def glass(x, y, w, h, r, color, a, shadow=.22, blur="b24", drop=.05):
    """A tinted translucent glass pane: same-color shadow, translucent fill, highlight along the top edge, bright rim"""
    out = rect(x, y + h * drop, w, h, r, mix(color, "#000000", .30), f'opacity="{shadow}" filter="url(#{blur})"')
    out += rect(x, y, w, h, r, color, f'opacity="{a}"')
    out += rect(x, y, w, h, r, G(("#FFFFFF", .34), ("#FFFFFF", .04), ("#FFFFFF", 0)))
    out += rect(x + .75, y + .75, w - 1.5, h - 1.5, r - .75, "none", f'stroke="{mix(color, "#000000", .25)}" stroke-opacity=".30" stroke-width="1.5"')
    out += rim(x + 1.5, y + 1.5, w - 3, h - 3, r - 1.5)
    return out

def folder_path(x, y, w, h, r, tw=.38, th=.15, ts=.11):
    tw, th, ts = w * tw, h * th, w * ts
    return (f"M{x+r},{y} L{x+tw},{y} C{x+tw+ts*.5},{y} {x+tw+ts*.5},{y+th} {x+tw+ts},{y+th} "
            f"L{x+w-r},{y+th} Q{x+w},{y+th} {x+w},{y+th+r} L{x+w},{y+h-r} Q{x+w},{y+h} {x+w-r},{y+h} "
            f"L{x+r},{y+h} Q{x},{y+h} {x},{y+h-r} L{x},{y+r} Q{x},{y} {x+r},{y} Z")

def folder(x, y, w, h, color):
    """Both back and front panels are translucent"""
    r = h * .17
    d = folder_path(x, y, w, h, r)
    fy = y + h * .31
    fh = y + h - fy
    if P["style"] == "orig":
        out = f'<path d="{d}" transform="translate(0,{h*.08:.1f})" fill="{color}" opacity=".13" filter="url(#b12)"/>'
        out += f'<path d="{d}" fill="{color}" opacity=".36"/>'
        out += f'<path d="{d}" fill="none" stroke="#FFFFFF" stroke-opacity=".56" stroke-width="2.5"/>'
        out += rect(x, fy, w, fh, r, G(mix(color, "#FFFFFF", .20), color), 'opacity=".34"')
        out += rect(x + 1.5, fy + 1.5, w - 3, fh - 3, r - 1.5, "none", 'stroke="#FFFFFF" stroke-opacity=".70" stroke-width="3"')
        return out
    cid = uid("c")
    D.append(f'<clipPath id="{cid}"><path d="{d}"/></clipPath>')
    # Shadow
    out = f'<path d="{d}" transform="translate(0,{h*.09:.1f})" fill="{color}" opacity=".20" filter="url(#b12)"/>'
    # Back panel: darker at top, lighter at bottom; a bright inner rim and a very thin same-color outer stroke
    out += f'<path d="{d}" fill="{G((color, .52), (color, .30))}"/>'
    out += f'<path d="{d}" fill="none" stroke="#FFFFFF" stroke-opacity=".55" stroke-width="5" clip-path="url(#{cid})"/>'
    out += f'<path d="{d}" fill="none" stroke="{color}" stroke-opacity=".34" stroke-width="1.5"/>'
    # Front panel: lighter at top, darker at bottom; a highlight layer over the upper half
    out += rect(x, fy, w, fh, r, G((mix(color, "#FFFFFF", .30), .34), (color, .48)))
    out += rect(x, fy, w, fh * .6, r, G(("#FFFFFF", .32), ("#FFFFFF", 0)))
    out += rect(x + .75, fy + .75, w - 1.5, fh - 1.5, r - .75, "none", f'stroke="{color}" stroke-opacity=".32" stroke-width="1.5"')
    out += rect(x + 2.75, fy + 2.75, w - 5.5, fh - 5.5, r - 2.75, "none", 'stroke="#FFFFFF" stroke-opacity=".82" stroke-width="2.5"')
    return out

def window(x, y, w, h, color):
    r = h * .185
    out = glass(x, y, w, h, r, color, P["body"])
    pad = h * .055
    cx, cw = x + w * .335, w * .665 - pad
    ch = h - pad * 2
    cr = r * .72
    out += rect(cx, y + pad, cw, ch, cr, "#FFFFFF", f'opacity="{P["card"]}"')
    out += rim(cx, y + pad, cw, ch, cr, .85, 2.5)
    ph = h * .105
    for i, o in enumerate((.95, .48, .48)):
        out += rect(x + w * .048, y + h * .13 + i * ph * 1.42, w * .24, ph, ph / 2, "#FFFFFF", f'opacity="{o}"')
    fw = cw * .56 * P["fscale"]
    fh = fw * .78
    out += folder(cx + (cw - fw) / 2, y + pad + (ch - fh) / 2 - h * .03, fw, fh, P["folder"])
    out += rect(cx + (cw - fw * .56) / 2, y + pad + (ch + fh) / 2 + h * .025, fw * .56, h * .05, h * .025, P["folder"], 'opacity=".20"')
    return out

def icon_e():
    """E: row of desktops + window"""
    b = rect(0, 0, 1024, 1024, 0, G(*P["bg"]))
    g = P["glow"]
    b += f'<circle cx="512" cy="610" r="250" fill="{P["main"]}" opacity="{g * .8:.2f}" filter="url(#b70)"/>'
    b += f'<circle cx="230" cy="800" r="190" fill="{P["left"]}" opacity="{g:.2f}" filter="url(#b70)"/>'
    b += f'<circle cx="810" cy="760" r="190" fill="{P["right"]}" opacity="{g:.2f}" filter="url(#b70)"/>'
    tw, th, gap = 168, 108, 34
    x0 = 512 - (tw * 3 + gap * 2) / 2
    for i, color in enumerate((P["left"], P["main"], P["right"])):
        x = x0 + i * (tw + gap)
        b += glass(x, 196, tw, th, 28, color, P["body"], shadow=.16, blur="b12", drop=.08)
        if i == 1:
            b += rect(x - 10, 186, tw + 20, th + 20, 38, "none", f'stroke="{P.get("ring", P["main"])}" stroke-opacity=".85" stroke-width="6"')
    b += window(190, 372, 644, 450, P["main"])
    return finish(b)

os.makedirs(OUT, exist_ok=True)
names = []
for pal in PALETTES:
    P = pal
    name = f'e-{pal["key"]}'
    open(os.path.join(OUT, name + ".svg"), "w").write(icon_e())
    names.append(name)
open(os.path.join(OUT, "palettes.txt"), "w").write("\n".join(f'{p["key"]}\t{p["name"]}' for p in PALETTES) + "\n")
print("Generated:", ", ".join(names))
