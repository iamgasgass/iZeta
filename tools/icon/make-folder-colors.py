# Cartelle colorate (vuota e con foglio) nella forma della cartella dell'app File, per tutti i
# colori dei tag dell'app File, l'azzurro predefinito, la cartella scura e il viola dell'icona di
# iZeta, in versione chiara e scura (aspetto di iOS).
# Uso: python3 make-folder-colors.py ../../Sources/iZeta/Resources/Assets.xcassets/Folders
import sys, os, json
from PIL import Image, ImageFilter, ImageChops
import geom
geom.SS = 1536; geom.K = geom.SS / 1024           # basta per 384 px (@3x)
from geom import fillet, mask_poly, fill, solid

# Forma delle cartelle delle liste, con le proporzioni della cartella dell'app File (misurate su
# un'icona a 174 px, scala 5,06): linguetta stretta e bassa, foglio bianco, fronte largo.
BACK = fillet([(150, 204), (386, 204), (434, 250), (874, 250), (874, 781), (150, 781)], [40, 34, 34, 50, 54, 54])
FRONT = fillet([(150, 308), (874, 308), (874, 781), (150, 781)], [44, 44, 54, 54])
SHEET = fillet([(176, 272), (848, 272), (848, 720), (176, 720)], [18, 18, 18, 18])
P = lambda v: v * geom.K
SS = geom.SS

def mix(a, b, t): return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))
W, K = (255, 255, 255), (0, 0, 0)

def derived(c):
    """Toni della cartella da un colore di sistema, con gli stessi rapporti dell'azzurro dell'app
    File: fronte chiaro in alto e più scuro in basso, retro uniforme come la parte alta del fronte."""
    return dict(back=(mix(c, W, 0.26), mix(c, W, 0.20)), front=(mix(c, W, 0.30), mix(mix(c, W, 0.18), K, 0.13)),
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
# azzurro predefinito: i colori misurati sulla cartella dell'app File
STD = dict(back=((70, 158, 248), (66, 152, 246)), front=((77, 171, 248), (46, 105, 222)), low=(10, 40, 110))
PALETTE["standard"] = (STD, STD)
# viola della cartella dell'icona di iZeta (uguale nell'icona chiara e scura)
IZ = dict(back=((130, 116, 250), (122, 108, 246)), front=((150, 136, 255), (94, 76, 226)), low=(30, 20, 90))
PALETTE["izeta"] = (IZ, IZ)
# cartella scura: stessa struttura degli altri colori, in toni grafite
DARK = dict(back=((74, 74, 79), (68, 68, 73)), front=((92, 92, 98), (48, 48, 52)), low=(0, 0, 0),
            sheet=((236, 236, 240), (214, 216, 222)))
PALETTE["dark"] = (DARK, DARK)

def render(t, filled):
    base = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
    back, front = mask_poly(BACK), mask_poly(FRONT)
    sh = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
    sh.putalpha(ImageChops.lighter(back, front).filter(ImageFilter.GaussianBlur(P(10))).point(lambda v: int(v * 0.16)))
    base = Image.alpha_composite(base, ImageChops.offset(sh, 0, int(P(6))))
    base = fill(base, back, t["back"][0] + (255,), t["back"][1] + (255,), 204, 308)
    # bordo chiaro in alto sul retro (linguetta compresa)
    brim = ImageChops.subtract(back, ImageChops.offset(back, 0, int(P(5))))
    base = solid(base, brim, (255, 255, 255), t.get("rim", 0.45) * 0.7)
    if filled:
        sheet = mask_poly(SHEET)
        st, sb = t.get("sheet", ((244, 252, 255), (232, 233, 236)))
        base = fill(base, sheet, st + (255,), sb + (255,), 272, 306)
        # ombra che il fronte proietta sul foglio (striscia grigia sotto il bianco)
        cast = ImageChops.subtract(ImageChops.offset(front, 0, -int(P(12))), front).filter(ImageFilter.GaussianBlur(P(4)))
        base = solid(base, ImageChops.multiply(cast, sheet), (90, 110, 120), 0.45)
    base = fill(base, front, t["front"][0] + (255,), t["front"][1] + (255,), 308, 781)
    # bordo chiaro in alto e riflesso sottile sul bordo inferiore del fronte
    rim = ImageChops.subtract(front, ImageChops.offset(front, 0, int(P(5))))
    base = solid(base, rim, (255, 255, 255), t.get("rim", 0.45))
    bottom = ImageChops.subtract(front, ImageChops.offset(front, 0, -int(P(4))))
    base = solid(base, bottom, (255, 255, 255), 0.22)
    # cartella centrata nel riquadro (204…781 in verticale)
    return base.crop(tuple(int(P(v)) for v in (120, 100, 904, 884)))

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
