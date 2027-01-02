#!/usr/bin/env python3
"""Makes the README's images in docs/ from the website's screenshots.

Run screenshots_test.dart first if the app's look changed. Needs Pillow.
"""
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SHOTS = ROOT / "website/src/assets/shots"
DOCS = ROOT / "docs"
PAGES = ["search", "for-you", "now-playing", "queue", "playlist"]


def shot(name, size):
    return Image.open(SHOTS / f"{name}.png").convert("RGB").resize(size, Image.LANCZOS)


def phones():
    """Two phone pages side by side on a transparent background."""
    w, h, gap = 390, 844, 40
    out = Image.new("RGBA", (w * 2 + gap, h), (0, 0, 0, 0))
    for i, page in enumerate(["for-you", "now-playing"]):
        out.paste(shot(f"phone-{page}", (w, h)), (i * (w + gap), 0))
    return out


def demo(path):
    """Each page for two seconds, with a short crossfade to the next."""
    pages = [shot(f"desktop-{p}", (800, 509)) for p in PAGES]
    frames, times = [], []
    for i, page in enumerate(pages):
        frames.append(page)
        times.append(2000)
        for step in (1, 2, 3):
            frames.append(Image.blend(page, pages[(i + 1) % len(pages)], step / 4))
            times.append(70)
    # One palette for all pages, so colours don't jump between them.
    sheet = Image.new("RGB", (800, 509 * len(pages)))
    for i, page in enumerate(pages):
        sheet.paste(page, (0, 509 * i))
    palette = sheet.quantize(256, method=Image.Quantize.MEDIANCUT)
    frames = [f.quantize(palette=palette, dither=Image.Dither.FLOYDSTEINBERG) for f in frames]
    frames[0].save(path, save_all=True, append_images=frames[1:], duration=times, loop=0, optimize=True)


if __name__ == "__main__":
    for page in ["search", "now-playing", "queue", "playlist"]:
        shot(f"desktop-{page}", (1100, 700)).save(DOCS / f"{page}.png", optimize=True)
    phones().save(DOCS / "phone.png", optimize=True)
    demo(DOCS / "demo.gif")
