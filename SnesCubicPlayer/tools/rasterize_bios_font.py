"""Regenerate the BIOS bitmap from BlockZone.ttf (requires Pillow)."""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

FONT_DIR = Path(__file__).resolve().parent.parent / "assets" / "fonts"
font = ImageFont.truetype(str(FONT_DIR / "BlockZone.ttf"), 16)
data = bytearray()
for code in range(32, 127):
    image = Image.new("1", (9, 16))
    ImageDraw.Draw(image).text((0, 0), chr(code), font=font, fill=1)
    if any(image.getpixel((8, y)) for y in range(16)):
        raise ValueError(f"glyph {code} does not fit in 8 pixels")
    for y in range(16):
        data.append(sum(0x80 >> x for x in range(8) if image.getpixel((x, y))))
(FONT_DIR / "bios_font.1bpp").write_bytes(data)
