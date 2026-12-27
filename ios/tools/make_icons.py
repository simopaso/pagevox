"""Draws the iPhone app icon from the Android launcher icon's shapes.

The Android icon is an adaptive vector (app/src/main/res/drawable/
ic_launcher_foreground.xml on an indigo background): three text lines flowing
into three waveform bars, all rounded pills. This draws the same pills at
1024 px, scaled up to fill an iPhone icon, which (unlike an Android launcher
mask) shows most of the square. Writes the light, dark and tinted variants iOS
asks for, and the lock-screen artwork used when a page has no image of its own.

Run from the repository root:  python ios/tools/make_icons.py
"""
from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 1024
SUPERSAMPLE = 4
INDIGO = (0x3A, 0x37, 0xB8)
WHITE = (0xFF, 0xFF, 0xFF)
ACCENT = (0xC9, 0xC7, 0xF8)

# The Android vector's pills, in its 108-unit viewport: (left, top, right, bottom).
LINES = [(28, 38, 48, 43), (28, 51, 48, 56), (28, 64, 42, 69)]
BARS = [(56, 44, 61, 64), (65, 36, 70, 72), (74, 42, 79, 66)]

# The art spans x 28..79 and y 36..72 of the viewport; centre it and let it fill
# about 62% of the icon's width.
ART_LEFT, ART_RIGHT, ART_TOP, ART_BOTTOM = 28, 79, 36, 72
SCALE = SIZE * 0.62 / (ART_RIGHT - ART_LEFT)
OFFSET_X = SIZE / 2 - (ART_LEFT + ART_RIGHT) / 2 * SCALE
OFFSET_Y = SIZE / 2 - (ART_TOP + ART_BOTTOM) / 2 * SCALE


def draw(background, line_colour, bar_colour):
    big = SIZE * SUPERSAMPLE
    mode = "RGBA"
    img = Image.new(mode, (big, big), background)
    d = ImageDraw.Draw(img)
    for shapes, colour in ((LINES, line_colour), (BARS, bar_colour)):
        for left, top, right, bottom in shapes:
            box = [
                (OFFSET_X + left * SCALE) * SUPERSAMPLE,
                (OFFSET_Y + top * SCALE) * SUPERSAMPLE,
                (OFFSET_X + right * SCALE) * SUPERSAMPLE,
                (OFFSET_Y + bottom * SCALE) * SUPERSAMPLE,
            ]
            radius = min(box[2] - box[0], box[3] - box[1]) / 2
            d.rounded_rectangle(box, radius=radius, fill=colour)
    return img.resize((SIZE, SIZE), Image.LANCZOS)


def main():
    root = Path(__file__).resolve().parents[1] / "PageVox" / "Assets.xcassets"
    icon = root / "AppIcon.appiconset"
    artwork = root / "Artwork.imageset"
    icon.mkdir(parents=True, exist_ok=True)
    artwork.mkdir(parents=True, exist_ok=True)

    # The main icon must be opaque.
    light = draw(INDIGO + (255,), WHITE + (255,), ACCENT + (255,)).convert("RGB")
    light.save(icon / "AppIcon.png")
    light.save(artwork / "Artwork.png")
    # Dark: the art on transparency, which iOS puts on its own dark backdrop.
    draw((0, 0, 0, 0), WHITE + (255,), ACCENT + (255,)).save(icon / "AppIcon-Dark.png")
    # Tinted: greyscale, which iOS colours with the user's tint.
    draw((0, 0, 0, 255), WHITE + (255,), (0xB0, 0xB0, 0xB0, 255)).convert("L").save(
        icon / "AppIcon-Tinted.png")


if __name__ == "__main__":
    main()
