#!/usr/bin/env python3
"""Generate the iOS app icon from the One Photo wordmark.

    python3 tools/make-app-icon.py

The icon is the One Photo mark the brand owner supplied: the black lowercase
"one" with a raised dot, centred on a white square. The 1024x1024 master lives
next to this script as `one-photo-icon.png`; every size `AppIcon.appiconset`
asks for (1x, 2x and 3x) is a Lanczos downscale of it.

iOS icons are opaque squares that the system masks; the PNGs written here are
RGB without an alpha channel, which App Store validation requires.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    print("Pillow is needed: pip install Pillow", file=sys.stderr)
    sys.exit(1)

ROOT = Path(__file__).resolve().parents[1]
# NOTE: the catalog must live *beside* `Resources/`, not inside it. `gen-project.py`
# carries `Resources` as a folder reference (copied verbatim into the bundle), and
# an `.xcassets` nested inside a folder reference is never compiled by `actool` --
# so the icon would silently never register. At this path `gen-project.py` picks it
# up as a `folder.assetcatalog` and Xcode compiles it normally.
OUT = ROOT / "ios" / "SpektraLab" / "Assets.xcassets" / "AppIcon.appiconset"
MASTER = Path(__file__).resolve().parent / "one-photo-icon.png"

# The sizes `AppIcon.appiconset` asks for, at 1x, 2x and 3x:
# (filename, pixels, idiom, logical point size, scale).
SIZES = [
    ("icon-20@2x.png", 40, "iphone", "20x20", "2x"),
    ("icon-20@3x.png", 60, "iphone", "20x20", "3x"),
    ("icon-29@2x.png", 58, "iphone", "29x29", "2x"),
    ("icon-29@3x.png", 87, "iphone", "29x29", "3x"),
    ("icon-40@2x.png", 80, "iphone", "40x40", "2x"),
    ("icon-40@3x.png", 120, "iphone", "40x40", "3x"),
    ("icon-60@2x.png", 120, "iphone", "60x60", "2x"),
    ("icon-60@3x.png", 180, "iphone", "60x60", "3x"),
    ("icon-76@1x.png", 76, "ipad", "76x76", "1x"),
    ("icon-76@2x.png", 152, "ipad", "76x76", "2x"),
    ("icon-83.5@2x.png", 167, "ipad", "83.5x83.5", "2x"),
    ("icon-1024.png", 1024, "ios-marketing", "1024x1024", "1x"),
]


def render_icon(size: int, master: Image.Image) -> Image.Image:
    """The wordmark icon at `size` pixels square, opaque RGB."""
    return master.resize((size, size), Image.LANCZOS).convert("RGB")


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    # `actool` requires the catalog's own `Contents.json`, not just the
    # `AppIcon.appiconset` one. Without it the catalog fails to compile and the
    # icon never registers.
    catalog = OUT.parent
    (catalog / "Contents.json").write_text(json.dumps(
        {"info": {"author": "xcode", "version": 1}}, indent=2), encoding="utf-8")

    if not MASTER.exists():
        print(f"missing icon master: {MASTER}", file=sys.stderr)
        sys.exit(1)
    master = Image.open(MASTER).convert("RGB")
    if master.size != (1024, 1024):
        print(f"icon master must be 1024x1024, got {master.size}", file=sys.stderr)
        sys.exit(1)

    for name, size, _, _, _ in SIZES:
        img = render_icon(size, master)
        img.save(OUT / name, "PNG")
        print(f"  {name} ({size}x{size})")

    # The `Contents.json` that tells `actool` which file is which.
    images = [{
        "filename": name,
        "idiom": idiom,
        "scale": scale,
        "size": logical,
    } for name, _, idiom, logical, scale in SIZES]
    (OUT / "Contents.json").write_text(json.dumps(
        {"images": images, "info": {"author": "xcode", "version": 1}}, indent=2), encoding="utf-8")
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
