#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors
"""Draws the app icon (concentric segmented rings on a light squircle) into the asset catalog.

Usage: python3 Tools/icon/make_icon.py   (needs Pillow)
Writes App/Resources/Assets.xcassets/AppIcon.appiconset/{icon_*.png, Contents.json}.
"""
import colorsys
import json
import math
import os

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
OUT = os.path.join(ROOT, "App", "Resources", "Assets.xcassets", "AppIcon.appiconset")
SCALE = 4  # supersampling
N = 1024 * SCALE


def squircle_mask(size, inset, radius):
    """macOS icon grid: an 824 pt rounded square inside 1024, with continuous-looking corners."""
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle([inset, inset, size - inset, size - inset], radius=radius, fill=255)
    return mask


def ring_segments(draw, cx, cy, r_in, r_out, segments, gap_deg):
    for start, length, color in segments:
        a0 = start + gap_deg / 2
        a1 = start + length - gap_deg / 2
        if a1 <= a0:
            continue
        points = []
        steps = max(8, int(length * 2))
        for i in range(steps + 1):
            a = math.radians(a0 + (a1 - a0) * i / steps)
            points.append((cx + r_out * math.cos(a), cy - r_out * math.sin(a)))
        for i in range(steps, -1, -1):
            a = math.radians(a0 + (a1 - a0) * i / steps)
            points.append((cx + r_in * math.cos(a), cy - r_in * math.sin(a)))
        draw.polygon(points, fill=color)


def rainbow(angle, ring, folder=True):
    # Mirrors the app's rainbow scheme: hue from angle, darker per ring, files paler.
    h = (angle % 360) / 360
    s = 0.63 if folder else 0.18
    v = 1.0 / (1 + 0.04 * ring) * (0.97 if folder else 0.92)
    r, g, b = colorsys.hsv_to_rgb(h, s, v)
    return (int(r * 255), int(g * 255), int(b * 255), 255)


def draw_icon():
    icon = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    inset, radius = 100 * SCALE, 185 * SCALE
    mask = squircle_mask(N, inset, radius)

    # Shadow under the squircle.
    shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    shadow_mask = squircle_mask(N, inset, radius).filter(ImageFilter.GaussianBlur(14 * SCALE))
    shadow_mask = ImageChops.offset(shadow_mask, 0, 10 * SCALE).point(lambda p: int(p * 0.35))
    shadow.putalpha(shadow_mask)
    icon = Image.alpha_composite(icon, shadow)

    # Background: a soft vertical gradient.
    background = Image.new("RGBA", (N, N))
    top, bottom = (250, 250, 252), (222, 226, 234)
    gradient = Image.linear_gradient("L").resize((N, N))
    background = Image.composite(Image.new("RGBA", (N, N), bottom + (255,)), Image.new("RGBA", (N, N), top + (255,)), gradient)
    plate = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    plate.paste(background, (0, 0), mask)
    icon = Image.alpha_composite(icon, plate)

    rings = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    draw = ImageDraw.Draw(rings)
    cx = cy = N / 2
    unit = 1024 * SCALE / 1024
    centre_r = 98 * unit
    breadth = 82 * unit
    gap = 1.4

    # Ring 0: folders; ring 1: some children; ring 2: a few deep ones. (start, length) in degrees.
    ring0 = [(90, 150), (240, 80), (320, 60), (20, 40), (60, 22), (82, 8)]
    ring1 = [(90, 90), (180, 46), (226, 14), (240, 55), (295, 25), (320, 36), (20, 24)]
    ring2 = [(90, 60), (150, 22), (240, 34), (320, 20)]
    for ring, segments in enumerate([ring0, ring1, ring2]):
        r_in = centre_r + ring * breadth + 6 * unit
        r_out = r_in + breadth - 10 * unit
        coloured = [(s, l, rainbow(s + l / 2, ring, folder=not (ring == 0 and s == 82))) for s, l in segments]
        ring_segments(draw, cx, cy, r_in, r_out, coloured, gap)

    # Centre disc.
    draw.ellipse([cx - centre_r + 6 * unit, cy - centre_r + 6 * unit, cx + centre_r - 6 * unit, cy + centre_r - 6 * unit],
                 fill=(255, 255, 255, 255), outline=(200, 204, 212, 255), width=int(3 * unit))

    ring_shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ring_shadow.putalpha(rings.getchannel("A").filter(ImageFilter.GaussianBlur(8 * SCALE)).point(lambda p: int(p * 0.25)))
    ring_shadow = ImageChops.offset(ring_shadow, 0, 6 * SCALE)
    icon = Image.alpha_composite(icon, ring_shadow)
    icon = Image.alpha_composite(icon, rings)
    return icon.resize((1024, 1024), Image.LANCZOS)


def main():
    os.makedirs(OUT, exist_ok=True)
    master = draw_icon()
    images = []
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = points * scale
            name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
            master.resize((pixels, pixels), Image.LANCZOS).save(os.path.join(OUT, name), optimize=True)
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})
    with open(os.path.join(OUT, "Contents.json"), "w") as f:
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")
    print("wrote", OUT)


if __name__ == "__main__":
    main()
