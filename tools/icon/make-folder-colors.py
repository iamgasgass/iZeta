# Cartelle colorate (vuota e con foglio) per tutti i colori dei tag dell'app File, l'azzurro
# predefinito e il viola dell'icona di iZeta, in versione chiara e scura (aspetto di iOS).
# Uso: python3 make-folder-colors.py ../../Sources/iZeta/Resources/Assets.xcassets/Folders
import sys, os, json
from PIL import Image, ImageFilter, ImageChops
import geom
geom.SS = 1536; geom.K = geom.SS / 1024           # basta per 384 px (@3x)
from geom import fillet, mask_poly, fill, solid, BACK, FRONT
P = lambda v: v * geom.K
SS = geom.SS

def mix(a, b, t): return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))
W, K = (255, 255, 255), (0, 0, 0)

def derived(c):
    """Toni della cartella da un colore di sistema: fronte più chiaro, retro più scuro."""
    return dict(back=(mix(c, K, 0.04), mix(c, K, 0.20)), front=(mix(c, W, 0.32), mix(c, W, 0.06)),
                low=mix(c, K, 0.55))

# colori dei tag dell'app File (UIColor.system*: chiaro, scuro)
SYSTEM = {
    "red":    ((255, 59, 48),  (255, 69, 58)),
    "orange": ((255, 149, 0),  (255, 159, 10)),
    "yellow": ((255, 204, 0),  (255, 214, 10)),
    "green":  ((52, 199, 89),  (48, 209, 88)),
    "blue":   ((0, 122, 255),  (10, 132, 255)),
    "purple": ((175, 82, 222), (191, 90, 242)),
    "gray":   ((142, 142, 147), (152, 152, 157)),
}
PALETTE = {k: (derived(l), derived(d)) for k, (l, d) in SYSTEM.items()}
# azzurro predefinito delle cartelle (come prima)
STD = dict(back=((70, 156, 226), (48, 132, 206)), front=((118, 196, 248), (74, 164, 236)), low=(20, 70, 140))
PALETTE["standard"] = (STD, STD)
# viola della cartella dell'icona di iZeta (uguale nell'icona chiara e scura)
IZ = dict(back=((88, 76, 212), (62, 50, 176)), front=((150, 136, 255), (102, 84, 232)), low=(30, 20, 90))
PALETTE["izeta"] = (IZ, IZ)
# cartella scura (stile cartelle in modalità scura): retro grigio, fronte quasi nero che schiarisce
# verso il basso, bordo superiore appena accennato; foglio meno abbagliante
DARK = dict(back=((70, 70, 72), (58, 58, 60)), front=((22, 22, 23), (43, 43, 44)), low=(0, 0, 0),
            rim=0.14, sheet=((228, 228, 232), (200, 202, 208)))
PALETTE["dark"] = (DARK, DARK)

def render(t, filled):
    base = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
    back, front = mask_poly(BACK), mask_poly(FRONT)
    sh = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
    sh.putalpha(ImageChops.lighter(back, front).filter(ImageFilter.GaussianBlur(P(14))).point(lambda v: int(v * 0.18)))
    base = Image.alpha_composite(base, ImageChops.offset(sh, 0, int(P(10))))
    base = fill(base, back, t["back"][0] + (255,), t["back"][1] + (255,), 204, 800)
    if filled:
        sheet = mask_poly(fillet([(180, 282), (844, 282), (844, 720), (180, 720)], [16, 16, 16, 16]))
        ssh = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
        ssh.putalpha(sheet.filter(ImageFilter.GaussianBlur(P(6))).point(lambda v: int(v * 0.16)))
        base = Image.alpha_composite(base, ImageChops.offset(ssh, 0, int(P(3))))
        st, sb = t.get("sheet", ((255, 255, 255), (236, 241, 247)))
        base = fill(base, sheet, st + (255,), sb + (255,), 282, 340)
        cast = ImageChops.subtract(ImageChops.offset(front, 0, -int(P(7))), front).filter(ImageFilter.GaussianBlur(P(3)))
        base = solid(base, ImageChops.multiply(cast, sheet), t["low"], 0.28)
    base = fill(base, front, t["front"][0] + (255,), t["front"][1] + (255,), 320, 812)
    rim = ImageChops.subtract(front, ImageChops.offset(front, 0, int(P(8))))
    base = solid(base, rim, (255, 255, 255), t.get("rim", 0.55))
    low = ImageChops.subtract(front, ImageChops.offset(front, 0, -int(P(9))))
    base = solid(base, low, t["low"], 0.18)
    return base.crop(tuple(int(P(v)) for v in (120, 150, 904, 934)))

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
json.dump({"info": {"author": "xcode", "version": 1}}, open(f"{out}/Contents.json", "w"), indent=2)
for key, (light, dark) in PALETTE.items():
    for filled in (False, True):
        name = f"Folder-{key}" + ("-filled" if filled else "")
        d = f"{out}/{name}.imageset"; os.makedirs(d, exist_ok=True)
        images = []
        for app, t in (("", light), ("-dark", dark)):
            img = render(t, filled)
            for scale, px in (("2x", 256), ("3x", 384)):
                fn = f"{name}{app}@{scale}.png"
                img.resize((px, px), Image.LANCZOS).save(f"{d}/{fn}", optimize=True)
                e = {"filename": fn, "idiom": "universal", "scale": scale}
                if app: e["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
                images.append(e)
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, open(f"{d}/Contents.json", "w"), indent=2)
        print(name)
