"""Draws the Apple TV icon, Top Shelf images and splash logo from the site's favicon (assets/favicon.svg).

    python make_art.py          (writes into App/Assets.xcassets and App/Resources)
"""

import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "App" / "Assets.xcassets"
BRAND = ASSETS / "App Icon & Top Shelf Image.brandassets"
INFO = {"author": "xcode", "version": 1}

GREEN = (47, 107, 69)
DARK = (21, 36, 27)
CREAM = (243, 245, 239)
MINT = (134, 211, 161)


def bug(size: int, color=CREAM, cut=GREEN, transparent_cut=False) -> Image.Image:
    """The Pyinsect bug from favicon.svg (64x64 viewBox), drawn at `size` px with smooth edges."""
    scale = size * 4 / 64
    big = Image.new("RGBA", (size * 4, size * 4), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    w = round(3.2 * scale)
    lines = [((27, 15), (22, 8)), ((37, 15), (42, 8)),
             ((21, 29), (12, 25)), ((21, 37), (11, 37)), ((22, 45), (13, 51)),
             ((43, 29), (52, 25)), ((43, 37), (53, 37)), ((42, 45), (51, 51))]
    for a, b in lines:
        p = [(a[0] * scale, a[1] * scale), (b[0] * scale, b[1] * scale)]
        d.line(p, fill=color, width=w)
        for x, y in p:
            d.ellipse((x - w / 2, y - w / 2, x + w / 2, y + w / 2), fill=color)
    d.ellipse(((32 - 6) * scale, (19 - 6) * scale, (32 + 6) * scale, (19 + 6) * scale), fill=color)
    d.ellipse(((32 - 12.5) * scale, (39 - 16) * scale, (32 + 12.5) * scale, (39 + 16) * scale), fill=color)
    cw = 2.6 * scale
    cut_color = (0, 0, 0, 0) if transparent_cut else cut
    d.rounded_rectangle((32 * scale - cw / 2, 25 * scale - cw / 2, 32 * scale + cw / 2, 54 * scale + cw / 2),
                        radius=cw / 2, fill=cut_color)
    return big.resize((size, size), Image.LANCZOS)


def backdrop(width: int, height: int) -> Image.Image:
    """Deep green with a soft lighter glow, like the site's night backdrop."""
    img = Image.new("RGB", (width, height), DARK)
    glow = Image.new("L", (width, height), 0)
    g = ImageDraw.Draw(glow)
    g.ellipse((-width * 0.2, -height * 0.6, width * 0.9, height * 1.1), fill=255)
    glow = glow.filter(ImageFilter.GaussianBlur(max(width, height) // 6))
    img.paste(Image.new("RGB", (width, height), GREEN), (0, 0), glow)
    return img


def save(img: Image.Image, path: Path) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path)
    return path.name


def contents(path: Path, data: dict) -> None:
    path.mkdir(parents=True, exist_ok=True)
    (path / "Contents.json").write_text(json.dumps({**data, "info": INFO}, indent=2) + "\n")


def image_stack(name: str, size: tuple[int, int], scales: list[int]) -> None:
    """A layered tvOS icon: back = backdrop, front = the bug (it floats when focused)."""
    stack = BRAND / f"{name}.imagestack"
    contents(stack, {"layers": [{"filename": "Front.imagestacklayer"}, {"filename": "Back.imagestacklayer"}]})
    for layer in ("Front", "Back"):
        folder = stack / f"{layer}.imagestacklayer"
        contents(folder, {})
        images = []
        for s in scales:
            w, h = size[0] * s, size[1] * s
            if layer == "Back":
                img = backdrop(w, h)
            else:
                img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
                b = bug(int(h * 0.72), transparent_cut=True)
                img.alpha_composite(b, ((w - b.width) // 2, (h - b.height) // 2))
            suffix = "" if s == 1 else f"@{s}x"
            images.append({"idiom": "tv", "filename": save(img, folder / "Content.imageset" / f"{layer.lower()}{suffix}.png"),
                           "scale": f"{s}x"})
        contents(folder / "Content.imageset", {"images": images})


def top_shelf(name: str, size: tuple[int, int]) -> None:
    folder = BRAND / f"{name}.imageset"
    images = []
    for s in (1, 2):
        w, h = size[0] * s, size[1] * s
        img = backdrop(w, h).convert("RGBA")
        b = bug(int(h * 0.5), transparent_cut=True)
        img.alpha_composite(b, (int(w * 0.5 - b.width * 0.5), int(h * 0.25)))
        suffix = "" if s == 1 else f"@{s}x"
        images.append({"idiom": "tv", "filename": save(img.convert("RGB"), folder / f"top{suffix}.png"), "scale": f"{s}x"})
    contents(folder, {"images": images})


def main() -> None:
    contents(ASSETS, {})
    contents(BRAND, {"assets": [
        {"size": "1280x768", "idiom": "tv", "filename": "App Icon - App Store.imagestack", "role": "primary-app-icon"},
        {"size": "400x240", "idiom": "tv", "filename": "App Icon.imagestack", "role": "primary-app-icon"},
        {"size": "2320x720", "idiom": "tv", "filename": "Top Shelf Image Wide.imageset", "role": "top-shelf-image-wide"},
        {"size": "1920x720", "idiom": "tv", "filename": "Top Shelf Image.imageset", "role": "top-shelf-image"},
    ]})
    image_stack("App Icon", (400, 240), [1, 2])
    image_stack("App Icon - App Store", (1280, 768), [1])
    top_shelf("Top Shelf Image Wide", (2320, 720))
    top_shelf("Top Shelf Image", (1920, 720))
    # Splash logo: the full favicon (rounded green square + bug).
    logo = Image.new("RGBA", (512, 512), (0, 0, 0, 0))
    ImageDraw.Draw(logo).rounded_rectangle((0, 0, 511, 511), radius=112, fill=GREEN)
    logo.alpha_composite(bug(512))
    save(logo, ROOT / "App" / "Resources" / "logo.png")


if __name__ == "__main__":
    main()
