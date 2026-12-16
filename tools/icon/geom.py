# Geometria comune dell'icona di iZeta (coordinate su 1024).
import math
from PIL import Image, ImageDraw, ImageChops

SS = 4096
K = SS / 1024
def P(v): return v * K

def fillet(points, radii, seg=48):
    """Poligono con ogni vertice raccordato da un arco di raggio dato (tracciato unico, senza scalini)."""
    out = []
    n = len(points)
    for i in range(n):
        px, py = points[i]; ax, ay = points[i - 1]; bx, by = points[(i + 1) % n]
        r = radii[i]
        u1 = (ax - px, ay - py); l1 = math.hypot(*u1); u1 = (u1[0] / l1, u1[1] / l1)
        u2 = (bx - px, by - py); l2 = math.hypot(*u2); u2 = (u2[0] / l2, u2[1] / l2)
        cos_t = max(-1, min(1, u1[0] * u2[0] + u1[1] * u2[1]))
        theta = math.acos(cos_t)
        if r <= 0 or theta < 1e-3 or abs(theta - math.pi) < 1e-3:
            out.append((px, py)); continue
        d = min(r / math.tan(theta / 2), l1 * 0.49, l2 * 0.49)
        r = d * math.tan(theta / 2)
        bis = (u1[0] + u2[0], u1[1] + u2[1]); lb = math.hypot(*bis); bis = (bis[0] / lb, bis[1] / lb)
        cdist = r / math.sin(theta / 2)
        cx, cy = px + bis[0] * cdist, py + bis[1] * cdist
        s = (px + u1[0] * d, py + u1[1] * d); e = (px + u2[0] * d, py + u2[1] * d)
        a0 = math.atan2(s[1] - cy, s[0] - cx); a1 = math.atan2(e[1] - cy, e[0] - cx)
        da = a1 - a0
        while da > math.pi: da -= 2 * math.pi
        while da < -math.pi: da += 2 * math.pi
        for j in range(seg + 1):
            a = a0 + da * j / seg
            out.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    return out

def mask_poly(pts):
    m = Image.new("L", (SS, SS), 0)
    ImageDraw.Draw(m).polygon([(P(x), P(y)) for x, y in pts], fill=255)
    return m

# cartella: retro con linguetta (un solo tracciato) e fronte
BACK = fillet([(150, 204), (404, 204), (466, 258), (874, 258), (874, 800), (150, 800)],
              [52, 34, 34, 64, 64, 64])
FRONT = fillet([(150, 320), (874, 320), (874, 812), (150, 812)], [62, 62, 62, 62])

def vgrad(top, bottom, y0=0, y1=1024):
    g = Image.new("RGBA", (SS, SS)); d = ImageDraw.Draw(g)
    Y0, Y1 = P(y0), P(y1)
    for y in range(SS):
        t = min(1, max(0, (y - Y0) / (Y1 - Y0)))
        d.line([(0, y), (SS, y)], fill=tuple(int(round(top[i] + (bottom[i] - top[i]) * t)) for i in range(4)))
    return g

def fill(base, m, top, bottom, y0=0, y1=1024):
    layer = vgrad(top, bottom, y0, y1)
    layer.putalpha(ImageChops.multiply(layer.getchannel("A"), m))
    return Image.alpha_composite(base, layer)

def solid(base, m, color, a=1.0):
    layer = Image.new("RGBA", (SS, SS), tuple(color[:3]) + (0,))
    layer.putalpha(m.point(lambda v: int(v * a)))
    return Image.alpha_composite(base, layer)

def rot_rect(cx, cy, w, h, ang, r=0):
    """Rettangolo (anche arrotondato) di lati w (lungo ang) e h, centrato in cx, cy (coord. 1024)."""
    c, s = math.cos(ang), math.sin(ang)
    pts = [(cx + dx * c - dy * s, cy + dx * s + dy * c) for dx, dy in [(-w/2, -h/2), (w/2, -h/2), (w/2, h/2), (-w/2, h/2)]]
    return fillet(pts, [r] * 4) if r > 0 else pts
