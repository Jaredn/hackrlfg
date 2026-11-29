"""Renders the UI textures HackrLFG ships in textures/ (white, tinted in Lua).

Usage: python make_textures.py <addon_dir>
All are 32x32 RGBA TGA (uncompressed), drawn at 8x and downsampled.
Rounded shapes use a 12-texel corner so Lua can 9-slice them.
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw

N = 32
K = 8  # supersample
W = (255, 255, 255, 255)


def canvas():
    img = Image.new("RGBA", (N * K, N * K), (255, 255, 255, 0))
    return img, ImageDraw.Draw(img)


def finish(img):
    return img.resize((N, N), Image.LANCZOS)


def k(*v):
    return [x * K for x in v]


def round_fill():
    img, d = canvas()
    d.rounded_rectangle(k(0, 0, N, N), radius=12 * K, fill=W)
    return finish(img)


def ring(width):
    img, d = canvas()
    d.rounded_rectangle(k(0, 0, N, N), radius=12 * K, fill=W)
    w = width
    d.rounded_rectangle(k(w, w, N - w, N - w), radius=(12 - w) * K, fill=(255, 255, 255, 0))
    return finish(img)


def stroke(points, width):
    img, d = canvas()
    pts = [(x * K, y * K) for x, y in points]
    d.line(pts, fill=W, width=int(width * K), joint="curve")
    r = width * K / 2
    for x, y in pts:
        d.ellipse((x - r, y - r, x + r, y + r), fill=W)
    return img, d


def check():
    img, _ = stroke([(7, 16.5), (13, 22.5), (25, 10)], 3.6)
    return finish(img)


def chevron():
    img, _ = stroke([(9, 12.5), (16, 19.5), (23, 12.5)], 2.8)
    return finish(img)


def cross():
    img, d = stroke([(9, 9), (23, 23)], 2.8)
    r = 1.4 * K
    d.line(k(23, 9, 9, 23), fill=W, width=int(2.8 * K))
    for x, y in ((23, 9), (9, 23)):
        d.ellipse((x * K - r, y * K - r, x * K + r, y * K + r), fill=W)
    return finish(img)


def plus_circle():
    img, d = canvas()
    w = 2.4
    d.ellipse(k(3, 3, 29, 29), outline=W, width=int(w * K))
    d.line(k(16, 10, 16, 22), fill=W, width=int(w * K))
    d.line(k(10, 16, 22, 16), fill=W, width=int(w * K))
    return finish(img)


def search():
    img, d = canvas()
    w = 2.6
    d.ellipse(k(5, 5, 22, 22), outline=W, width=int(w * K))
    d.line(k(19.5, 19.5, 27, 27), fill=W, width=int(w * K))
    r = w * K / 2
    d.ellipse((27 * K - r, 27 * K - r, 27 * K + r, 27 * K + r), fill=W)
    return finish(img)


def arrows():
    # up arrow on the left, down arrow on the right (lucide ArrowUpDown)
    img, d = canvas()
    w = int(2.4 * K)
    d.line(k(10, 6, 10, 26), fill=W, width=w)
    d.line(k(5, 11, 10, 6, 15, 11), fill=W, width=w, joint="curve")
    d.line(k(22, 6, 22, 26), fill=W, width=w)
    d.line(k(17, 21, 22, 26, 27, 21), fill=W, width=w, joint="curve")
    return finish(img)


def gear():
    # cog: a disc with 8 square teeth and a round hole
    import math
    img, d = canvas()
    c, body, tip, half = 16, 10.5, 15, 2.6
    d.ellipse(k(c - body, c - body, c + body, c + body), fill=W)
    for i in range(8):
        a = i * math.pi / 4
        ux, uy = math.cos(a), math.sin(a)
        px, py = -uy, ux
        pts = [((c + ux * r + px * w) * K, (c + uy * r + py * w) * K)
               for r, w in ((8, -half), (tip, -half), (tip, half), (8, half))]
        d.polygon(pts, fill=W)
    d.ellipse(k(c - 4.5, c - 4.5, c + 4.5, c + 4.5), fill=(255, 255, 255, 0))
    return finish(img)


def main():
    out = Path(sys.argv[1]) / "textures"
    out.mkdir(parents=True, exist_ok=True)
    shapes = {
        "round": round_fill(),
        "ring": ring(2),     # 1px border at a 6px radius
        "halo": ring(4),     # 3px focus ring at a 9px radius
        "ring_sm": ring(3),  # 1px border at a 4px radius (checkboxes)
        "check": check(),
        "chevron": chevron(),
        "x": cross(),
        "plus": plus_circle(),
        "search": search(),
        "sort": arrows(),
        "gear": gear(),
    }
    for name, img in shapes.items():
        img.save(out / f"{name}.tga", compression=None)
        print(out / f"{name}.tga")


if __name__ == "__main__":
    main()
