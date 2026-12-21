#!/usr/bin/env python3
"""Generate Koyomi C2 icon assets.

Design (chosen by Lo, 2026-12-21): deep indigo ground, one large washi
crescent moon, one vermilion dot at lower right. Minimalist Japanese;
no calendar lines, seal, text or other symbols.
Geometry is defined on a 1024x1024 unit canvas and scaled without
stretching for wide / tvOS compositions.
"""
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent
INDIGO = (31, 42, 68, 255)      # #1F2A44
WASHI = (247, 243, 235, 255)    # #F7F3EB
VERMILION = (196, 62, 45, 255)  # #C43E2D

# Unit-canvas geometry (1024 square), matching the approved C2 reference.
MOON = (212, 212, 812, 812)     # washi disc
CUT = (407, 158, 917, 758)      # indigo disc that carves the crescent
DOT = (672, 672, 752, 752)      # vermilion dot


def _scaled(box, ox, oy, s):
    return [ox + box[0] * s, oy + box[1] * s, ox + box[2] * s, oy + box[3] * s]


def draw_moon(im, ox, oy, s):
    """Draw the crescent with a transparent cut (mask), so it also works
    on the transparent tvOS middle layer."""
    mask = Image.new('L', im.size, 0)
    md = ImageDraw.Draw(mask)
    md.ellipse(_scaled(MOON, ox, oy, s), fill=255)
    md.ellipse(_scaled(CUT, ox, oy, s), fill=0)
    im.paste(Image.new('RGBA', im.size, WASHI), (0, 0), mask)


def draw_dot(im, ox, oy, s):
    ImageDraw.Draw(im).ellipse(_scaled(DOT, ox, oy, s), fill=VERMILION)


def compose(w, h, background=True, moon=True, dot=True):
    """Render the C2 composition centred in a w x h canvas, supersampled.
    The 1024-unit square is scaled to fit the height, never stretched."""
    ss = 4
    im = Image.new('RGBA', (w * ss, h * ss), INDIGO if background else (0, 0, 0, 0))
    s = (h * ss) / 1024.0
    ox = (w * ss - 1024 * s) / 2.0
    oy = 0.0
    if moon:
        draw_moon(im, ox, oy, s)
    if dot:
        draw_dot(im, ox, oy, s)
    return im.resize((w, h), Image.LANCZOS)


def square(size=1024):
    return compose(size, size)


def wide(w, h):
    return compose(w, h)


def tv_layer(kind, w=800, h=480):
    if kind == 'back':
        return compose(w, h, background=True, moon=False, dot=False)
    if kind == 'middle':
        return compose(w, h, background=False, moon=True, dot=False)
    return compose(w, h, background=False, moon=False, dot=True)


def save(im, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    im.save(path)
    print(path.relative_to(REPO), im.size)


if __name__ == '__main__':
    icon = square(1024)
    save(icon, ROOT / 'preview-square-1024.png')
    save(icon, REPO / 'docs/assets/koyomi-icon-square.png')
    appicon = REPO / 'Koyomi/Assets.xcassets/AppIcon.appiconset'
    for size in [40, 58, 60, 80, 87, 120, 180, 76, 152, 167, 1024]:
        save(icon.resize((size, size), Image.LANCZOS), appicon / f'Icon-{size}.png')
    save(wide(1920, 720), ROOT / 'tvOS/top-shelf-1920x720.png')
    save(wide(3840, 1440), ROOT / 'tvOS/top-shelf-3840x1440.png')
    save(wide(1600, 600), ROOT / 'preview-wide-1600x600.png')
    save(wide(1600, 600), REPO / 'docs/assets/koyomi-icon-wide.png')
    for kind in ['back', 'middle', 'front']:
        save(tv_layer(kind, 400, 240), ROOT / f'tvOS/layer-{kind}-400x240.png')
        save(tv_layer(kind, 800, 480), ROOT / f'tvOS/layer-{kind}-800x480.png')
