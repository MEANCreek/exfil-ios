#!/usr/bin/env python3
"""Draws Exfil's app icon: a worn military-style extraction marker.

Run from the repo root:  python3 Tools/make_icon.py
It writes every size into Limelight/Images.xcassets/AppIcon.appiconset.
"""
import math
import os
import random

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

S = 1024
KHAKI = (196, 181, 132)
FLARE = (120, 255, 110)
OUT = "Limelight/Images.xcassets/AppIcon.appiconset"
FONT = "/System/Library/Fonts/Supplemental/DIN Condensed Bold.ttf"

random.seed(7)


def noise(size, scale, lo, hi):
    """Blurred random noise, values between lo and hi."""
    small = Image.effect_noise((max(1, size // scale), max(1, size // scale)), 64).convert("L")
    img = small.resize((size, size), Image.BICUBIC)
    return img.point(lambda v: int(lo + (hi - lo) * v / 255))


def background():
    # Dark olive-charcoal with a soft centre light and a heavy vignette
    bg = Image.new("RGB", (S, S), (14, 15, 12))
    glow = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(glow)
    for r in range(720, 0, -8):
        v = int(150 * (1 - r / 720) ** 1.6)
        d.ellipse((S / 2 - r, S * 0.46 - r, S / 2 + r, S * 0.46 + r), fill=v)
    bg = Image.composite(Image.new("RGB", (S, S), (62, 64, 50)), bg, glow)

    # Grain and blotchy grime
    grain = Image.effect_noise((S, S), 40).convert("L").point(lambda v: int(v * 0.18))
    bg = ImageChops.add(bg, Image.merge("RGB", [grain] * 3), 1, -18)
    grime = noise(S, 48, 0, 35)
    bg = ImageChops.subtract(bg, Image.merge("RGB", [grime] * 3))

    # Fine scratches
    sc = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(sc)
    for _ in range(70):
        x, y = random.uniform(0, S), random.uniform(0, S)
        a = random.uniform(-0.5, 0.5) + random.choice([0, math.pi / 2])
        n = random.uniform(30, 160)
        d.line((x, y, x + n * math.cos(a), y + n * math.sin(a)), fill=random.randint(18, 40), width=1)
    bg = ImageChops.add(bg, Image.merge("RGB", [sc] * 3))
    return bg


def wear(mask, amount):
    """Eat chips out of a mask so it looks painted on and worn."""
    chips = noise(S, 6, 0, 255).point(lambda v: 0 if v < amount else 255)
    fine = Image.effect_noise((S, S), 90).convert("L").point(lambda v: 0 if v < amount // 2 else 255)
    return ImageChops.multiply(mask, ImageChops.multiply(chips, fine))


def paint(base, mask, color, amount=70):
    mask = wear(mask, amount)
    return Image.composite(Image.new("RGB", (S, S), color), base, mask)


def chevrons():
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    cx = S / 2
    w, t = 255, 78  # half width, stroke thickness
    for i, top in enumerate((285, 395)):
        h = 150
        pts = [(cx - w, top + h), (cx, top), (cx + w, top + h),
               (cx + w, top + h + t), (cx, top + t), (cx - w, top + h + t)]
        d.polygon(pts, fill=255 if i == 0 else 205)
    return m


def brackets():
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    p, L, t = 118, 120, 22
    for sx, sy in ((p, p), (S - p, p), (p, S - p), (S - p, S - p)):
        dx = 1 if sx < S / 2 else -1
        dy = 1 if sy < S / 2 else -1
        d.rectangle(sorted_box(sx, sy, sx + dx * L, sy + dy * t), fill=150)
        d.rectangle(sorted_box(sx, sy, sx + dx * t, sy + dy * L), fill=150)
    return m


def sorted_box(x0, y0, x1, y1):
    return (min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1))


def label():
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    font = ImageFont.truetype(FONT, 200)
    text = "EXFIL"
    spacing = 26
    widths = [d.textlength(c, font=font) for c in text]
    total = sum(widths) + spacing * (len(text) - 1)
    x = (S - total) / 2
    y = 668
    for c, wd in zip(text, widths):
        d.text((x, y), c, font=font, fill=255)
        x += wd + spacing
    # Stencil bridges: a thin horizontal cut through every letter
    box = m.getbbox()
    # (placed between the E's top and middle bars so every letter stays readable)
    cut = box[1] + (box[3] - box[1]) * 0.27
    d.rectangle((0, cut - 5, S, cut + 5), fill=0)
    return m


def flare(base):
    # Green extraction flare above the chevrons
    cx, cy = S / 2, 190
    g = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(g)
    d.ellipse((cx - 120, cy - 120, cx + 120, cy + 120), fill=120)
    g = g.filter(ImageFilter.GaussianBlur(60))
    base = Image.composite(Image.new("RGB", (S, S), FLARE), base, g)
    core = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(core)
    d.ellipse((cx - 30, cy - 30, cx + 30, cy + 30), fill=255)
    core = core.filter(ImageFilter.GaussianBlur(6))
    base = Image.composite(Image.new("RGB", (S, S), (225, 255, 215)), base, core)
    return base


def main():
    img = background()
    img = paint(img, brackets(), KHAKI, 45)
    img = flare(img)
    img = paint(img, chevrons(), KHAKI, 45)
    img = paint(img, label(), (214, 204, 170), 35)

    os.makedirs(OUT, exist_ok=True)
    img.save(os.path.join(OUT, "1024x icon.png"))
    sizes = {
        "Icon-App-29x29@1x.png": 29, "Icon-App-29x29@2x.png": 58, "Icon-App-29x29@2x-1.png": 58,
        "Icon-App-29x29@3x.png": 87, "Icon-App-40x40@1x.png": 40, "Icon-App-40x40@2x.png": 80,
        "Icon-App-40x40@2x-1.png": 80, "Icon-App-40x40@3x.png": 120, "Icon-App-60x60@2x.png": 120,
        "Icon-App-60x60@3x.png": 180, "Icon-App-76x76@1x.png": 76, "Icon-App-76x76@2x.png": 152,
        "Icon-App-83.5x83.5@2x.png": 167,
    }
    for name, px in sizes.items():
        img.resize((px, px), Image.LANCZOS).save(os.path.join(OUT, name))


if __name__ == "__main__":
    main()
