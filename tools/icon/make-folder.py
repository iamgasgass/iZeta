# Cartella delle liste: stessa geometria della cartella dell'icona (geom.py), senza cerniera e
# senza sfondo, nei toni azzurri delle cartelle di iOS.
import sys
from PIL import Image, ImageFilter, ImageChops
from geom import *
base = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
back, front = mask_poly(BACK), mask_poly(FRONT)
sh = Image.new("RGBA", (SS, SS), (0, 0, 0, 0))
sh.putalpha(ImageChops.lighter(back, front).filter(ImageFilter.GaussianBlur(P(14))).point(lambda v: int(v * 0.18)))
base = Image.alpha_composite(base, ImageChops.offset(sh, 0, int(P(10))))
base = fill(base, back, (70, 156, 226, 255), (48, 132, 206, 255), 204, 800)
base = fill(base, front, (118, 196, 248, 255), (74, 164, 236, 255), 320, 812)
rim = ImageChops.subtract(front, ImageChops.offset(front, 0, int(P(8))))
base = solid(base, rim, (255, 255, 255), 0.55)
low = ImageChops.subtract(front, ImageChops.offset(front, 0, -int(P(9))))
base = solid(base, low, (20, 70, 140), 0.18)
box = (P(120), P(150), P(904), P(934))
img = base.crop(tuple(int(v) for v in box))
out = sys.argv[1]
for name, px in [("FolderIcon.png", 128), ("FolderIcon@2x.png", 256), ("FolderIcon@3x.png", 384)]:
    img.resize((px, px), Image.LANCZOS).save(f"{out}/{name}")
