# Draws the PCB Review app icon: a black solder mask board with white silkscreen,
# a few copper traces under the mask, gold (ENIG) vias, and a silkscreen magnifier with a check mark.
# Usage: python3 Icon/make-icon.py <output folder>
#   writes foreground.png (for Icon/AppIcon.icon), full.png (square artwork) and
#   AppIcon.png (legacy macOS tile, for Sources/PCBReview/Resources/AppIcon.png).
import sys, os
from PIL import Image, ImageDraw

S = 4            # supersampling
N = 1024
out = sys.argv[1]

SILK = (242, 242, 238, 255)
COPPER_UNDER_MASK = (46, 48, 53, 255)   # copper shows as a faint sheen through black mask
GOLD = (214, 176, 98, 255)
HOLE = (8, 8, 10, 255)


def s(v):
    return int(round(v * S))


def foreground():
    W = N * S
    im = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)

    def line(pts, color, w):
        pts = [(s(x), s(y)) for x, y in pts]
        d.line(pts, fill=color, width=s(w), joint="curve")
        for p in pts:
            d.ellipse([p[0] - s(w / 2), p[1] - s(w / 2), p[0] + s(w / 2), p[1] + s(w / 2)], fill=color)

    def via(x, y, r=24, hole=10):
        d.ellipse([s(x - r), s(y - r), s(x + r), s(y + r)], fill=GOLD)
        d.ellipse([s(x - hole), s(y - hole), s(x + hole), s(y + hole)], fill=HOLE)

    # Copper traces under the mask, with 45° bends, running off the edges (the system mask trims them).
    T = 20
    line([(-20, 330), (250, 330), (330, 410), (330, 470)], COPPER_UNDER_MASK, T); via(330, 470)
    line([(-20, 420), (200, 420), (250, 470), (250, 600)], COPPER_UNDER_MASK, T); via(250, 600)
    line([(-20, 720), (240, 720), (330, 630)], COPPER_UNDER_MASK, T); via(330, 630)
    line([(560, -20), (560, 180), (620, 240), (1044, 240)], COPPER_UNDER_MASK, T); via(760, 240)
    line([(680, -20), (680, 130), (720, 170), (1044, 170)], COPPER_UNDER_MASK, T)
    line([(470, 1044), (470, 860)], COPPER_UNDER_MASK, T); via(470, 860)

    # Silkscreen: a chip outline with pin 1 dot, top left.
    d.rounded_rectangle([s(200), s(160), s(330), s(250)], radius=s(6), outline=SILK, width=s(9))
    d.ellipse([s(216), s(176), s(236), s(196)], fill=SILK)

    # Magnifier, drawn like silkscreen: a white ring and handle, a check mark in the lens.
    cx, cy, r = 600, 560, 200
    ring = 34
    # Darken the board under the lens a little, so it reads as glass.
    lens = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(lens).ellipse([s(cx - r), s(cy - r), s(cx + r), s(cy + r)], fill=(255, 255, 255, 18))
    im.alpha_composite(lens)
    hx0, hy0 = cx + (r + ring / 2) * 0.7071, cy + (r + ring / 2) * 0.7071
    line([(hx0 + 6, hy0 + 6), (hx0 + 175, hy0 + 175)], SILK, 62)
    d.ellipse([s(cx - r - ring / 2), s(cy - r - ring / 2), s(cx + r + ring / 2), s(cy + r + ring / 2)],
              outline=SILK, width=s(ring))
    check = [(cx - 95, cy + 5), (cx - 25, cy + 75), (cx + 100, cy - 70)]
    line(check, SILK, 46)
    return im.resize((N, N), Image.LANCZOS)


def background(size):
    # Black solder mask: a soft top light falling off to near black.
    top, bottom = (40, 41, 45), (8, 8, 10)
    g = Image.new("RGBA", (1, size))
    for y in range(size):
        t = (y / (size - 1)) ** 0.9
        g.putpixel((0, y), tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    return g.resize((size, size))


def squircle_mask(size, n=4.2):
    W = size * S
    m = Image.new("L", (W, W), 0)
    px = m.load()
    h = W / 2
    for y in range(W):
        v = abs((y + 0.5 - h) / h) ** n
        if v >= 1:
            continue
        xr = (1 - v) ** (1 / n) * h
        for x in range(int(h - xr), int(h + xr)):
            px[x, y] = 255
    return m.resize((size, size), Image.LANCZOS)


fg = foreground()
os.makedirs(out, exist_ok=True)
fg.save(os.path.join(out, "foreground.png"))
# Full-bleed square artwork, for systems that mask it themselves.
full = background(N); full.alpha_composite(fg); full.save(os.path.join(out, "full.png"))
# Legacy .icns artwork: the macOS squircle on Apple's grid (824 pt in 1024), no frame, no border.
tile = full.resize((824, 824), Image.LANCZOS)
tile.putalpha(squircle_mask(824))
canvas = Image.new("RGBA", (N, N), (0, 0, 0, 0))
canvas.alpha_composite(tile, (100, 100))
canvas.save(os.path.join(out, "AppIcon.png"))
