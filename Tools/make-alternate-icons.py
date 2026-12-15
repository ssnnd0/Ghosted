#!/usr/bin/env python3
"""Draws Ghosted's alternate home-screen icons into Ghosted/AlternateIcons/.

The icons are original artwork in a generic "maps app" style (a folded paper map, a grid with a
pin, a winding route). They deliberately do NOT reproduce Google Maps or Apple Maps logos or
trademarks.

    python3 Tools/make-alternate-icons.py          (needs Pillow)

Each icon is written as <Name>@2x.png (120 px) and <Name>@3x.png (180 px), the loose-file form
that CFBundleAlternateIcons in Info.plist refers to. Full-bleed squares with no alpha: iOS adds
the rounded corners itself.
"""
import math
import os

from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Ghosted", "AlternateIcons")
S = 2048          # drawing size; downsampled for output


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(top, bottom, diagonal=False):
    img = Image.new("RGB", (S, S))
    px = img.load()
    for y in range(S):
        for x in range(S):
            t = ((x + y) / (2 * S)) if diagonal else (y / S)
            px[x, y] = lerp(top, bottom, t)
    return img


def pin(d, cx, cy, r, body, dot):
    """Map pin: a circle with a tip below it, and a dot in the middle."""
    tip = (cx, cy + r * 2.1)
    # Tangent points from the tip to the circle.
    dist = tip[1] - cy
    a = math.acos(r / dist)
    left = (cx - r * math.sin(a), cy + r * math.cos(a))
    right = (cx + r * math.sin(a), cy + r * math.cos(a))
    d.polygon([left, tip, right], fill=body)
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=body)
    d.ellipse([cx - r * 0.42, cy - r * 0.42, cx + r * 0.42, cy + r * 0.42], fill=dot)


def thick(d, pts, width, fill):
    d.line(pts, fill=fill, width=width, joint="curve")
    for x, y in (pts[0], pts[-1]):
        d.ellipse([x - width / 2, y - width / 2, x + width / 2, y + width / 2], fill=fill)


def atlas():
    img = Image.new("RGB", (S, S), (243, 238, 223))
    d = ImageDraw.Draw(img)
    d.polygon([(0, 0), (900, 0), (760, 520), (0, 640)], fill=(190, 219, 170))          # park
    d.ellipse([1380, 1280, 1980, 1760], fill=(190, 219, 170))                          # second park
    river = [(1500, 0), (1380, 380), (1560, 760), (1300, 1180), (1480, 1560), (1260, S)]
    thick(d, river, 190, (156, 202, 238))                                              # river
    thick(d, [(0, 1500), (700, 1260), (1300, 1000), (S, 760)], 120, (250, 214, 120))   # main road
    thick(d, [(260, S), (420, 1300), (360, 0)], 70, (255, 255, 255))                   # streets
    thick(d, [(0, 1000), (S, 1180)], 60, (255, 255, 255))
    thick(d, [(900, 0), (1000, S)], 54, (255, 255, 255))
    # Folds: alternate panels are slightly shaded, with a crease between them.
    shade = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shade)
    sd.rectangle([S // 3, 0, 2 * S // 3, S], fill=(40, 30, 10, 26))
    for x in (S // 3, 2 * S // 3):
        sd.line([(x, 0), (x, S)], fill=(60, 45, 20, 70), width=8)
        sd.line([(x + 10, 0), (x + 10, S)], fill=(255, 255, 255, 110), width=8)
    img = Image.alpha_composite(img.convert("RGBA"), shade).convert("RGB")
    d = ImageDraw.Draw(img)
    pin(d, 1010, 800, 250, (234, 88, 62), (255, 255, 255))
    return img


def grid():
    img = gradient((14, 27, 51), (27, 62, 98))
    d = ImageDraw.Draw(img)
    step = S // 8
    for i in range(1, 8):
        d.line([(i * step, 0), (i * step, S)], fill=(46, 82, 125), width=6)
        d.line([(0, i * step), (S, i * step)], fill=(46, 82, 125), width=6)
    thick(d, [(180, 1780), (700, 1500), (900, 1100), (1500, 1000), (1880, 520)], 90, (70, 200, 230))
    pin(d, 1010, 700, 270, (255, 255, 255), (27, 62, 98))
    return img


def route():
    img = gradient((20, 184, 166), (79, 70, 229), diagonal=True)
    d = ImageDraw.Draw(img)
    path = []
    for i in range(0, 101):
        t = i / 100
        x = 420 + 1200 * t
        y = 1500 - 1000 * t + 330 * math.sin(t * math.pi * 2.2)
        path.append((x, y))
    thick(d, path, 150, (255, 255, 255))
    sx, sy = path[0]
    d.ellipse([sx - 130, sy - 130, sx + 130, sy + 130], fill=(255, 255, 255))
    d.ellipse([sx - 62, sy - 62, sx + 62, sy + 62], fill=(20, 184, 166))
    ex, ey = path[-1]
    d.ellipse([ex - 150, ey - 150, ex + 150, ey + 150], fill=(255, 255, 255))
    d.ellipse([ex - 70, ey - 70, ex + 70, ey + 70], fill=(79, 70, 229))
    return img


def conic(cx, cy, stops, size=S):
    """Angular gradient: stops is [(degrees, (r,g,b)), ...] sorted, wrapping around."""
    img = Image.new("RGB", (size, size))
    px = img.load()
    for y in range(size):
        for x in range(size):
            a = (math.degrees(math.atan2(y - cy, x - cx)) + 90) % 360
            for i in range(len(stops)):
                a0, c0 = stops[i]
                a1, c1 = stops[(i + 1) % len(stops)]
                if i == len(stops) - 1:
                    a1 += 360
                aa = a if a >= a0 else a + 360
                if a0 <= aa <= a1:
                    px[x, y] = lerp(c0, c1, (aa - a0) / (a1 - a0))
                    break
    return img


def pin_mask(cx, cy, r):
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    pin(d, cx, cy, r, 255, 0)
    return m


def prism():
    """Our own pin shape filled with a sweep of colours, on a pale tile."""
    img = Image.new("RGB", (S, S), (244, 246, 250))
    cx, cy, r = 1024, 860, 520
    fill = conic(cx, cy, [(0, (236, 64, 122)), (70, (255, 160, 40)), (140, (250, 220, 60)),
                          (210, (40, 190, 120)), (280, (40, 140, 230)), (330, (150, 90, 230))])
    img.paste(fill, (0, 0), pin_mask(cx, cy, r))
    d = ImageDraw.Draw(img)
    d.ellipse([cx - 190, cy - 190, cx + 190, cy + 190], fill=(244, 246, 250))   # solid centre
    d.ellipse([cx - 90, cy - 90, cx + 90, cy + 90], fill=(60, 70, 110))
    return img


def roads():
    """Pastel blocks, a sweeping road and a blue arrow badge in the lower right."""
    img = Image.new("RGB", (S, S), (246, 241, 226))
    d = ImageDraw.Draw(img)
    d.polygon([(0, 0), (1100, 0), (700, 760), (0, 520)], fill=(168, 222, 150))        # green
    d.polygon([(0, 1250), (640, 1020), (860, S), (0, S)], fill=(248, 178, 206))       # pink
    d.ellipse([1500, 180, 1980, 640], fill=(168, 222, 150))
    curve = []
    for i in range(0, 101):
        t = i / 100
        curve.append((60 + 1930 * t, 1750 - 1450 * t - 520 * math.sin(t * math.pi)))
    thick(d, curve, 230, (255, 255, 255))
    thick(d, curve, 150, (255, 212, 90))
    # Blue badge with a white navigation arrow.
    bx, by, br = 1380, 1380, 330
    d.ellipse([bx - br - 24, by - br - 24, bx + br + 24, by + br + 24], fill=(255, 255, 255))
    d.ellipse([bx - br, by - br, bx + br, by + br], fill=(36, 128, 245))
    d.polygon([(bx, by - 210), (bx + 150, by + 170), (bx, by + 70), (bx - 150, by + 170)], fill=(255, 255, 255))
    return img


def folded():
    """Three folded panels, each a different tone, with orange roads and a red pin."""
    img = Image.new("RGB", (S, S), (255, 255, 255))
    d = ImageDraw.Draw(img)
    third = S // 3
    tones = [(70, 150, 235), (118, 188, 90), (36, 120, 215)]
    for i, tone in enumerate(tones):
        top = 260 if i % 2 == 0 else 120
        bottom = S - 120 if i % 2 == 0 else S - 260
        d.polygon([(i * third, top), ((i + 1) * third, 120 if i % 2 == 0 else 260),
                   ((i + 1) * third, S - 260 if i % 2 == 0 else S - 120), (i * third, bottom)], fill=tone)
    d.rectangle([0, 0, S, 120], fill=(236, 240, 246))
    d.rectangle([0, S - 120, S, S], fill=(236, 240, 246))
    thick(d, [(120, 1500), (700, 1100), (1200, 1250), (1900, 640)], 110, (255, 176, 36))
    thick(d, [(500, 300), (560, 1700)], 70, (255, 176, 36))
    pin(d, 1050, 720, 270, (240, 66, 53), (240, 240, 240))
    return img


def cyan():
    """A friendly cyan tile: a white pin over a curving road."""
    img = gradient((70, 215, 250), (20, 160, 235))
    d = ImageDraw.Draw(img)
    thick(d, [(160, 1700), (700, 1480), (1300, 1620), (1900, 1380)], 150, (255, 255, 255))
    pin(d, 1024, 700, 340, (255, 255, 255), (28, 150, 232))
    return img


ICONS = {"AtlasIcon": atlas, "GridIcon": grid, "RouteIcon": route, "PrismIcon": prism,
         "RoadsIcon": roads, "FoldedIcon": folded, "SkyIcon": cyan}

if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    for name, draw in ICONS.items():
        big = draw()
        for suffix, size in (("@2x", 120), ("@3x", 180)):
            big.resize((size, size), Image.LANCZOS).save(os.path.join(OUT, f"{name}{suffix}.png"))
        big.resize((1024, 1024), Image.LANCZOS).save(f"/tmp/{name}-preview.png")
        print("wrote", name)
