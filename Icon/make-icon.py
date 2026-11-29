import sys, os
from PIL import Image, ImageDraw, ImageFilter
S = 4            # supersampling
N = 1024
out = sys.argv[1]
GOLD = (226, 182, 92, 255)

def foreground():
    W = N * S
    im = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    def s(v): return int(v * S)
    def line(pts, w=30):
        pts = [(s(x), s(y)) for x, y in pts]
        d.line(pts, fill=GOLD, width=s(w), joint="curve")
        for p in pts:
            d.ellipse([p[0]-s(w/2), p[1]-s(w/2), p[0]+s(w/2), p[1]+s(w/2)], fill=GOLD)
    def via(x, y, r=34, hole=15):
        d.ellipse([s(x-r), s(y-r), s(x+r), s(y+r)], fill=GOLD)
        d.ellipse([s(x-hole), s(y-hole), s(x+hole), s(y+hole)], fill=(18, 70, 38, 255))
    # Traces with 45° bends, running off the edges (the system mask trims them).
    line([(-20, 300), (330, 300), (430, 400), (430, 470)]); via(430, 500)
    line([(-20, 430), (250, 430), (330, 510), (330, 600)]); via(330, 630)
    line([(-20, 560), (170, 560)]); via(200, 560)
    line([(-20, 740), (250, 740), (330, 660)])
    line([(530, -20), (530, 240), (620, 330), (1044, 330)])
    line([(670, -20), (670, 190), (740, 260), (1044, 260)])
    line([(440, 1044), (440, 820), (500, 760)])
    # A chip outline, top left.
    d.rounded_rectangle([s(170), s(140), s(300), s(230)], radius=s(10), outline=(240, 240, 235, 255), width=s(9))
    d.ellipse([s(190), s(160), s(212), s(182)], fill=(240, 240, 235, 255))
    # Magnifier with a check mark.
    cx, cy, r = 600, 590, 205
    hx0, hy0 = cx + r * 0.72, cy + r * 0.72
    d.line([(s(hx0), s(hy0)), (s(hx0 + 190), s(hy0 + 190))], fill=(40, 42, 48, 255), width=s(70))
    d.line([(s(hx0 + 40), s(hy0 + 40)), (s(hx0 + 175), s(hy0 + 175))], fill=(78, 80, 90, 255), width=s(38))
    lens = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ld = ImageDraw.Draw(lens)
    ld.ellipse([s(cx-r), s(cy-r), s(cx+r), s(cy+r)], fill=(150, 205, 170, 150))
    im.alpha_composite(lens)
    d.ellipse([s(cx-r), s(cy-r), s(cx+r), s(cy+r)], outline=(238, 240, 242, 255), width=s(36))
    check = [(cx-105, cy+5), (cx-25, cy+85), (cx+115, cy-80)]
    d.line([(s(x), s(y)) for x, y in check], fill=(255, 255, 255, 255), width=s(62), joint="curve")
    for x, y in (check[0], check[2]):
        d.ellipse([s(x-31), s(y-31), s(x+31), s(y+31)], fill=(255, 255, 255, 255))
    return im.resize((N, N), Image.LANCZOS)

def background(size):
    top, bottom = (36, 120, 68), (20, 78, 44)
    g = Image.new("RGBA", (1, size))
    for y in range(size):
        t = y / (size - 1)
        g.putpixel((0, y), tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    return g.resize((size, size))

def squircle_mask(size, n=4.2):
    W = size * S
    m = Image.new("L", (W, W), 0)
    px = m.load()
    h = W / 2
    for y in range(W):
        v = abs((y + 0.5 - h) / h) ** n
        if v >= 1: continue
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
