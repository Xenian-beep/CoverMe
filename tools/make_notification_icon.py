"""Builds the status-bar icon for new-chapter notifications from the app icon.

Run from the project root:

    py -m pip install pillow          (once)
    py tools\\make_notification_icon.py

Reads assets/icons/icon_app.png and writes android/app/src/main/res/drawable-<density>/ic_notification.png
(24dp at mdpi, hdpi, xhdpi, xxhdpi, xxxhdpi). Android draws a status-bar icon as a flat shape, so the result is
white on transparent: the picture's outline, with its background left out.

How the outline is found:
  - an icon with a transparent background: its opaque parts are the shape
  - an icon on a solid background (opaque square): everything that differs from the corner colour is the shape

Pass another file as the first argument to use it instead, and --threshold N (default 70, 0-255) if the outline
comes out too fat or too thin on a solid-background icon. Lower it to include more of a glow, raise it to keep only
the brightest parts.
"""
import os
import sys

from PIL import Image, ImageChops, ImageFilter

SIZES = {'mdpi': 24, 'hdpi': 36, 'xhdpi': 48, 'xxhdpi': 72, 'xxxhdpi': 96}
RES = os.path.join('android', 'app', 'src', 'main', 'res')
CONTENT = 22 / 24  # the shape fills 22 of the 24 dp, as Android recommends


def outline(img: Image.Image, threshold: int) -> Image.Image:
    rgba = img.convert('RGBA')
    alpha = rgba.getchannel('A')
    if alpha.getextrema()[0] < 250:  # has transparency: use it
        return alpha
    bg = rgba.getpixel((0, 0))[:3]  # opaque: the corner colour is the background
    diff = ImageChops.difference(rgba.convert('RGB'), Image.new('RGB', rgba.size, bg))
    r, g, b = diff.split()
    strongest = ImageChops.lighter(ImageChops.lighter(r, g), b)  # any colour channel, so blue and purple count too
    mask = strongest.point(lambda v: 255 if v > threshold else 0)
    return mask.filter(ImageFilter.MedianFilter(9))  # drops specks and frayed edges that mean nothing at 24 px


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    threshold = 70
    if '--threshold' in sys.argv:
        threshold = int(sys.argv[sys.argv.index('--threshold') + 1])
        args = [a for a in args if a != str(threshold)]
    src = args[0] if args else os.path.join('assets', 'icons', 'icon_app.png')

    mask = outline(Image.open(src), threshold)
    box = mask.getbbox()
    if box is None:
        sys.exit('Nothing left after removing the background. Try a lower --threshold.')
    mask = mask.crop(box)

    for density, size in SIZES.items():
        inner = max(1, round(size * CONTENT))
        scale = inner / max(mask.size)
        w, h = max(1, round(mask.width * scale)), max(1, round(mask.height * scale))
        shape = mask.resize((w, h), Image.LANCZOS)

        icon = Image.new('RGBA', (size, size), (255, 255, 255, 0))
        white = Image.new('RGBA', (w, h), (255, 255, 255, 255))
        white.putalpha(shape)
        icon.paste(white, ((size - w) // 2, (size - h) // 2), white)

        folder = os.path.join(RES, f'drawable-{density}')
        os.makedirs(folder, exist_ok=True)
        icon.save(os.path.join(folder, 'ic_notification.png'))
        print(f'wrote drawable-{density}/ic_notification.png ({size}x{size})')

    xml = os.path.join(RES, 'drawable', 'ic_notification.xml')
    if os.path.exists(xml):
        print(f'\nNow delete {xml} (the placeholder book); the PNGs replace it.')


if __name__ == '__main__':
    main()
