#!/usr/bin/env python3
"""Draws every app icon from one description. Needs rsvg-convert and ImageMagick."""
import json, pathlib, shutil, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / 'branding'
INK, PAPER, BLUE = '#0B0B0F', '#FFFFFF', '#0A84FF'

# name: background, stem, dot, glow. Keep in step with iconLooks in theme.dart.
ICONS = {
    'Night': (INK, PAPER, BLUE, False), 'Day': (PAPER, INK, '#007AFF', False),
    'Neon': ('#07070B', '#3DF5FF', '#FF3DF2', True), 'Ember': ('#FF5A36', PAPER, '#2B0A02', False),
    'Forest': ('#0F3D2E', '#EAF7EF', '#5BE49B', False), 'Violet': ('#5B3DF5', PAPER, '#FFD84D', False),
    'Mono': ('#1C1C1E', '#8E8E93', PAPER, False),
}
I = 'M50 47V77'


def mark(m, dot, glow=False):
    """The i in a 100 x 100 square."""
    def shape(extra=''):
        return (f'<g{extra}><path d="{I}" fill="none" stroke="{m}" '
                f'stroke-width="{10 if glow else 15}" stroke-linecap="round" stroke-linejoin="round"/>'
                f'<circle cx="50" cy="23" r="9" fill="{dot}"/></g>')
    if not glow:
        return shape()
    blur = '<filter id="g" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="{}"/></filter>'
    return (blur.format(5) + blur.format(1.6).replace('"g"', '"h"')
            + shape(' filter="url(#g)" opacity=".9"') + shape(' filter="url(#h)" opacity=".8"') + shape())


def svg(w, h, body, back=None):
    r = f'<rect width="{w}" height="{h}" fill="{back}"/>' if back else ''
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}">{r}{body}</svg>\n'


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data)
    return path


def png(source, path, width, opaque=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['rsvg-convert', '-w', str(width), '-o', path, source], check=True)
    # Apple refuses icons with an alpha channel.
    flat = ['-alpha', 'off'] if opaque else []
    subprocess.run(['magick', path, *flat, '-strip', '-define', 'png:exclude-chunks=date,time', path], check=True)


def place(body, x, y, size):
    return f'<g transform="translate({x} {y}) scale({size / 100})">{body}</g>'


def icons():
    ios, res = ROOT / 'app/ios/Runner/Assets.xcassets', ROOT / 'app/android/app/src/main/res'
    for name, (back, m, dot, glow) in ICONS.items():
        full = write(OUT / f'icons/{name.lower()}.svg', svg(1024, 1024, place(mark(m, dot, glow), 182, 182, 660), back))
        png(full, OUT / f'icons/{name.lower()}.png', 1024, True)
        front = write(OUT / 'build/front.svg', svg(108, 108, place(mark(m, dot, glow), 27, 27, 54)))
        if name == 'Night':
            folder = ios / 'AppIcon.appiconset'
            for i in json.loads((folder / 'Contents.json').read_text())['images']:
                size = float(i['size'].split('x')[0]) * int(i['scale'][0])
                png(full, folder / i['filename'], round(size), True)
            for density, scale in [('m', 1), ('h', 1.5), ('xh', 2), ('xxh', 3), ('xxxh', 4)]:
                png(full, res / f'mipmap-{density}dpi/ic_launcher.png', round(48 * scale), True)
                png(front, res / f'mipmap-{density}dpi/ic_launcher_foreground.png', round(108 * scale))
            write(res / 'values/colors.xml',
                  f'<?xml version="1.0" encoding="utf-8"?>\n<resources><color name="ink">{back}</color></resources>\n')
            continue
        folder, low = ios / f'Icon{name}.appiconset', f'icon_{name.lower()}'
        png(full, folder / 'icon.png', 1024, True)
        write(folder / 'Contents.json', json.dumps({
            'images': [{'filename': 'icon.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}],
            'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')
        png(full, res / f'mipmap-xxxhdpi/{low}.png', 192, True)
        png(front, res / f'mipmap-xxxhdpi/{low}_foreground.png', 432)
        write(res / f'mipmap-anydpi-v26/{low}.xml', f'''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background><color android:color="{back}"/></background>
    <foreground android:drawable="@mipmap/{low}_foreground"/>
</adaptive-icon>
''')
    shutil.rmtree(OUT / 'build')


if __name__ == '__main__':
    icons()
