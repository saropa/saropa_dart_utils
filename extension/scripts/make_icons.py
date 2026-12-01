"""Regenerate the Saropa Utils icons: media/icon.png (store) and media/icon-activitybar.svg.

Run:  python extension/scripts/make_icons.py
Needs Pillow. Drawn at 4x and downsampled so edges are anti-aliased without a
SVG rasterizer dependency. The palette and frame (cream tile, soft border, lilac
and orange dots) match the other Saropa extensions so the set reads as one family.
Motif: a dart in a target -- "Dart" plus "scan/find the match".
"""
from pathlib import Path

from PIL import Image, ImageDraw

MEDIA = Path(__file__).resolve().parent.parent / "media"
SIZE, SS = 256, 4  # final px, supersample factor

# Saropa family palette (sampled from the sibling extension icons).
CREAM, BORDER = (244, 240, 230), (212, 205, 192)
GREEN, PLUM, CORAL = (85, 171, 117), (58, 45, 78), (240, 128, 96)
LILAC, ORANGE, WHITE = (203, 156, 214), (245, 163, 75), (251, 249, 243)


def s(*v):
    """Scale 256-space coordinates to the supersampled canvas."""
    return [x * SS for x in v]


def circle(d, cx, cy, r, **kw):
    d.ellipse(s(cx - r, cy - r, cx + r, cy + r), **kw)


def draw_fins(d, tail, tip):
    """Draw symmetric fins whose bases lie on the shaft, flaring backwards past the tail."""
    dx, dy = tip[0] - tail[0], tip[1] - tail[1]
    n = (dx * dx + dy * dy) ** 0.5
    ux, uy = dx / n, dy / n  # unit vector along the shaft (tail -> tip)
    nx, ny = -uy, ux  # unit normal, used to flare each fin to its own side

    def pt(along, side):
        return (tail[0] + ux * along + nx * side, tail[1] + uy * along + ny * side)

    for side in (-1, 1):
        # Base A-B sits on the shaft axis; outer point O sits behind the tail and off-axis.
        d.polygon(s(*pt(8, 0), *pt(36, 0), *pt(-8, side * 24)), fill=CORAL)


def draw_store_icon():
    img = Image.new("RGBA", (SIZE * SS,) * 2, (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # Tile: border-coloured rounded square with a cream inset (transparent corners).
    d.rounded_rectangle(s(0, 0, 256, 256), radius=44 * SS, fill=BORDER)
    d.rounded_rectangle(s(5, 5, 251, 251), radius=39 * SS, fill=CREAM)
    # Target: green ring, white face, coral bullseye.
    cx, cy = 132, 140
    circle(d, cx, cy, 78, fill=GREEN)
    circle(d, cx, cy, 62, fill=WHITE)
    circle(d, cx, cy, 40, outline=PLUM, width=6 * SS)
    circle(d, cx, cy, 16, fill=CORAL)
    # Dart: plum shaft from the upper-left into the bullseye, coral fletching at the tail.
    d.line(s(64, 72, cx, cy), fill=PLUM, width=11 * SS)
    circle(d, 64, 72, 5.5, fill=PLUM)  # round the tail cap
    # Fletching: two fins anchored ON the shaft near its tail and swept back, mirrored about
    # the shaft axis. (Earlier hard-coded triangles floated left of the tail, detached.)
    draw_fins(d, (64, 72), (cx, cy))
    # Signature accent dots, top right.
    circle(d, 204, 56, 7, fill=LILAC)
    circle(d, 222, 80, 6, fill=ORANGE)
    img.resize((SIZE, SIZE), Image.LANCZOS).save(MEDIA / "icon.png")


# Monochrome glyph: currentColor so VS Code tints it for every theme (24px, stroke 1.8
# to match the sibling activity-bar icons). The shaft runs to the fletching chevron's vertex
# (3,3) so the fins attach to it instead of floating off the tail.
ACTIVITYBAR_SVG = (
    '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" '
    'fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" '
    'stroke-linejoin="round"><circle cx="13" cy="13" r="8.5"/><circle cx="13" cy="13" r="3.8"/>'
    '<path d="M13 13L3 3"/><path d="M13 9.2L13 13L9.2 13"/><path d="M6.5 3L6.5 6.5L3 6.5"/></svg>\n'
)

if __name__ == "__main__":
    MEDIA.mkdir(exist_ok=True)
    draw_store_icon()
    (MEDIA / "icon-activitybar.svg").write_text(ACTIVITYBAR_SVG, encoding="utf-8")
