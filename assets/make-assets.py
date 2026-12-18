#!/usr/bin/env python3
"""Build the toast images from the installed Bitwarden desktop app.

    make-assets.py APP_ASAR OUT_DIR [FONT_TTF]

Copies Bitwarden's app icon (images/icon.png) out of its app.asar and renders three
728x364 hero banners (the toast's 2:1 hero size at 2x) from its white wordmark
(images/logo-white@2x.png): Bitwarden blue with an amber (waiting), red (refused) or
grey (unreachable) stripe. Toasts can't set a background colour, so the banner carries
the branding.

The images are Bitwarden's own, read from the local install, so none ship with this
repo. Banners need Pillow; without it only the icon is written.
"""
import json
import struct
import sys

W, H = 728, 364
TOP, BOTTOM = (0x17, 0x5D, 0xDC), (0x0B, 0x3B, 0x9A)  # Bitwarden blue -> deeper blue
BANNERS = {
    "banner-waiting.png": ("SSH signature waiting for unlock", (0xFF, 0xBF, 0x00)),
    "banner-refused.png": ("SSH signature refused", (0xE4, 0x50, 0x5A)),
    "banner-unreachable.png": ("SSH agent not answering", (0xB0, 0xB8, 0xC4)),
}


def read_asar(path, member):
    """Return one file from an Electron asar archive (header: pickled JSON index)."""
    with open(path, "rb") as f:
        _, header_size, _, json_size = struct.unpack("<4I", f.read(16))
        index = json.loads(f.read(json_size))
        node = index
        for part in member.split("/"):
            node = node["files"][part]
        f.seek(8 + header_size + int(node["offset"]))
        data = f.read(node["size"])
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{member} is not a PNG")
    return data


def render_banners(logo_png, out_dir, font_path):
    import io

    from PIL import Image, ImageDraw, ImageFont

    try:
        font = ImageFont.truetype(font_path, 34) if font_path else ImageFont.load_default(34)
    except OSError:
        font = ImageFont.load_default(34)

    logo = Image.open(io.BytesIO(logo_png)).convert("RGBA")
    lw = 440
    logo = logo.resize((lw, round(logo.height * lw / logo.width)), Image.LANCZOS)

    # Diagonal-ish vertical gradient, computed once and reused for every banner.
    base = Image.new("RGB", (W, H))
    px = base.load()
    for y in range(H):
        for x in range(W):
            t = min(1, (y / H) * 0.8 + (x / W) * 0.2)
            px[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM))
    base.paste(logo, ((W - lw) // 2, 118), logo)

    for name, (caption, accent) in BANNERS.items():
        img = base.copy()
        d = ImageDraw.Draw(img)
        tw = d.textlength(caption, font=font)
        d.text(((W - tw) / 2, 118 + logo.height + 34), caption, font=font, fill=(255, 255, 255))
        d.rectangle([0, H - 14, W, H], fill=accent)
        img.save(f"{out_dir}/{name}", optimize=True)
        print(f"wrote {out_dir}/{name}")


def main():
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    asar, out_dir = sys.argv[1], sys.argv[2]
    font = sys.argv[3] if len(sys.argv) == 4 else None

    with open(f"{out_dir}/bitwarden.png", "wb") as f:
        f.write(read_asar(asar, "images/icon.png"))
    print(f"wrote {out_dir}/bitwarden.png")

    try:
        render_banners(read_asar(asar, "images/logo-white@2x.png"), out_dir, font)
    except ImportError:
        print("Pillow not installed (apt install python3-pil): skipping banners", file=sys.stderr)


if __name__ == "__main__":
    main()
