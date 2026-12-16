import sys, math
from PIL import Image, ImageChops, ImageFilter
from geom import *

def build(variant):
    if variant == "light":
        base = vgrad((253, 253, 255, 255), (230, 232, 240, 255))
    elif variant == "dark":
        base = vgrad((44, 44, 50, 255), (12, 12, 16, 255))
    else:
        base = Image.new("RGBA", (SS, SS), (0, 0, 0, 255))
    tinted = variant == "tinted"
    back, front = mask_poly(BACK), mask_poly(FRONT)

    sh = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
    sh.putalpha(ImageChops.lighter(back, front).filter(ImageFilter.GaussianBlur(P(26)))
                .point(lambda v: int(v * (0.26 if variant == "light" else 0.6))))
    base = Image.alpha_composite(base, ImageChops.offset(sh, 0, int(P(22))))
    if tinted:
        base = fill(base, back, (140, 140, 140, 255), (112, 112, 112, 255), 204, 800)
        base = fill(base, front, (236, 236, 236, 255), (198, 198, 198, 255), 320, 812)
    else:
        base = fill(base, back, (88, 76, 212, 255), (62, 50, 176, 255), 204, 800)
        base = fill(base, front, (150, 136, 255, 255), (102, 84, 232, 255), 320, 812)
    # bordo superiore luminoso del fronte e ombra interna in basso
    rim = ImageChops.subtract(front, ImageChops.offset(front, 0, int(P(8))))
    base = solid(base, rim, (255, 255, 255), 0.6)
    low = ImageChops.subtract(front, ImageChops.offset(front, 0, -int(P(9))))
    base = solid(base, low, (30, 20, 90) if not tinted else (90, 90, 90), 0.22)

    # ---------- Z a cerniera ----------
    L, R, T, B, th = 380, 644, 436, 704, 58
    ink = (52, 38, 156) if not tinted else (112, 112, 112)
    top_bar = mask_poly(fillet([(L, T), (R, T), (R, T + th), (L, T + th)], [th / 2] * 4))
    bot_bar = mask_poly(fillet([(L, B - th), (R, B - th), (R, B), (L, B)], [th / 2] * 4))
    # diagonale: dal termine destro della barra alta al termine sinistro di quella bassa
    # estremi calcolati in modo che i bordi della diagonale tocchino le barre esattamente dove
    # finisce la parte arrotondata (nessuno scalino): bordo sinistro a (L + th/2, B - th),
    # bordo destro a (R - th/2, T + th)
    y0, y1 = T + th / 2, B - th / 2
    x0, x1 = R - th * 0.6, L + th * 0.6
    for _ in range(60):
        phi = math.atan2(y1 - y0, x0 - x1)               # inclinazione rispetto all'orizzontale
        hw = (th / 2) / math.sin(phi)                    # mezza larghezza orizzontale del nastro
        slope = (x0 - x1) / (y1 - y0)                    # dx per dy, verso il basso a sinistra
        # bordo sinistro a quota B - th:  x1 + slope*(y1-(B-th)) - hw = L + th/2
        x1 = L + th / 2 + hw - slope * (y1 - (B - th))
        # bordo destro a quota T + th:   x0 - slope*((T+th)-y0) + hw = R - th/2
        x0 = R - th / 2 - hw + slope * ((T + th) - y0)
    ang = math.atan2(y1 - y0, x1 - x0)
    length = math.hypot(x1 - x0, y1 - y0)
    ux, uy = (x1 - x0) / length, (y1 - y0) / length
    nx, ny = -uy, ux
    band = mask_poly(rot_rect((x0 + x1) / 2, (y0 + y1) / 2, length, th, ang))
    clip = mask_poly([(0, T + th / 2), (1024, T + th / 2), (1024, B - th / 2), (0, B - th / 2)])
    band = ImageChops.multiply(band, clip)
    glyph = ImageChops.lighter(ImageChops.lighter(top_bar, bot_bar), band)
    # incavo: luce sotto, inchiostro sopra
    base = solid(base, ImageChops.subtract(ImageChops.offset(glyph, 0, int(P(3))), glyph), (255, 255, 255), 0.35)
    base = solid(base, glyph, ink, 0.55)

    # denti: dal cursore alla barra bassa, alternati ai lati della linea centrale e incastrati
    # parte visibile della diagonale: tra il bordo inferiore della barra alta e quello superiore della bassa
    s_top = (T + th - y0) / uy          # dove la diagonale esce dalla barra alta
    s_bot = (B - th - y0) / uy - th * 0.42   # prima della barra bassa, con margine per la larghezza del dente
    slider_len = th * 1.30
    s_start = s_top + slider_len * 0.55
    n = 10
    step = (s_bot - s_start) / n
    teeth = Image.new("L", (SS, SS), 0)
    for i in range(n):
        s = s_start + step * (i + 0.5)
        cx, cy = x0 + ux * s, y0 + uy * s
        side = 1 if i % 2 == 0 else -1
        # dente: dal bordo del nastro fino a poco oltre il centro
        off = side * th * 0.11
        tooth = mask_poly(rot_rect(cx + nx * off, cy + ny * off, step * 0.70, th * 0.62, ang, r=step * 0.16))
        teeth = ImageChops.lighter(teeth, tooth)
    base = solid(base, teeth, (238, 234, 255) if not tinted else (236, 236, 236), 0.96)

    # cursore: allineato alla diagonale, appena sotto la barra alta
    sc = s_top + slider_len * 0.08
    scx, scy = x0 + ux * sc, y0 + uy * sc
    body = rot_rect(scx, scy, slider_len, th * 1.12, ang, r=th * 0.24)
    slider = mask_poly(body)
    gold_top, gold_bot = ((255, 222, 132, 255), (242, 172, 62, 255)) if not tinted else ((222, 222, 222, 255), (178, 178, 178, 255))
    edge = slider.filter(ImageFilter.MaxFilter(9))
    base = solid(base, edge, (150, 92, 20) if not tinted else (120, 120, 120), 0.35)
    base = fill(base, slider, gold_top, gold_bot, scy - th * 0.6, scy + th * 0.6)
    # tiretto del cursore e linguetta che pende verso il basso a destra, nello spazio libero della Z
    pull_ang = ang - math.pi / 2          # perpendicolare alla diagonale, verso il basso a destra
    pux, puy = math.cos(pull_ang), math.sin(pull_ang)
    if puy < 0: pux, puy, pull_ang = -pux, -puy, pull_ang + math.pi
    plen, pw = th * 1.45, th * 0.70
    pcx, pcy = scx + pux * (th * 0.30 + plen / 2), scy + puy * (th * 0.30 + plen / 2)
    pull = mask_poly(rot_rect(pcx, pcy, plen, pw, pull_ang, r=pw * 0.5))
    pedge = pull.filter(ImageFilter.MaxFilter(9))
    base = solid(base, pedge, (150, 92, 20) if not tinted else (120, 120, 120), 0.35)
    base = fill(base, pull, gold_top, gold_bot, pcy - plen / 2, pcy + plen / 2)
    hx, hy = pcx + pux * plen * 0.22, pcy + puy * plen * 0.22
    hole = mask_poly(rot_rect(hx, hy, pw * 0.42, pw * 0.42, 0, r=pw * 0.21))
    base = solid(base, hole, ink, 0.85)
    # perno che unisce linguetta e cursore
    pin = mask_poly(rot_rect(scx + pux * th * 0.18, scy + puy * th * 0.18, th * 0.34, th * 0.34, 0, r=th * 0.17))
    base = solid(base, pin, (200, 128, 30) if not tinted else (150, 150, 150), 0.9)
    # riflesso sul bordo alto del cursore
    gl = ImageChops.subtract(slider, ImageChops.offset(slider, 0, int(P(5))))
    base = solid(base, gl, (255, 246, 214) if not tinted else (250, 250, 250), 0.8)

    img = base.convert("RGB").resize((1024, 1024), Image.LANCZOS)
    return img.convert("L").convert("RGB") if tinted else img

out = sys.argv[1]
for v, name in [("light", "AppIcon.png"), ("dark", "AppIcon-Dark.png"), ("tinted", "AppIcon-Tinted.png")]:
    build(v).save(f"{out}/{name}")
