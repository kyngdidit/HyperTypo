#!/usr/bin/env python3
"""Иконки HyperTypo: значок приложения и шаблонные иконки строки меню.

Знак «Два алфавита»: синий круг — латиница, оранжевый — кириллица,
тёмное пересечение — момент переключения.

Запуск: pip install pillow && python3 tools/draw_icons.py
Результат:
  Resources/AppIcon.iconset/*.png      — значок (10 размеров; в .icns собирает build-app.sh)
  Resources/MenuBarIcon[@2x].png       — строка меню: обычное состояние
  Resources/MenuBarIconAlert[@2x].png  — строка меню: нет «Универсального доступа»
"""
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "Resources"

BLUE = (30, 110, 255)
ORANGE = (255, 128, 40)
INK = (24, 24, 42)


def app_icon() -> Image.Image:
    k = 2                      # рисуем вдвое крупнее и уменьшаем — ровные края
    s, pad, r = 1024 * k, 100 * k, 185 * k
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))

    # тень под плашкой (поля 100 px вокруг плашки 824 px — стандартная сетка значков macOS)
    shadow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([pad, pad + 14 * k, s - pad, s - pad + 14 * k], r, fill=(0, 0, 0, 70))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(18 * k)))

    plate = Image.new("L", (s, s), 0)
    ImageDraw.Draw(plate).rounded_rectangle([pad, pad, s - pad, s - pad], r, fill=255)
    bg = Image.new("RGBA", (s, s))
    d = ImageDraw.Draw(bg)
    for y in range(s):                                   # почти белый, едва заметный градиент
        t = y / s
        c = tuple(int(255 * (1 - t) + v * t) for v in (242, 242, 246))
        d.line([(0, y), (s, y)], fill=c + (255,))
    img.paste(bg, (0, 0), plate)

    def circle(cx: float) -> Image.Image:
        m = Image.new("L", (s, s), 0)
        rad = 210 * k
        ImageDraw.Draw(m).ellipse([cx * k - rad, 512 * k - rad, cx * k + rad, 512 * k + rad], fill=255)
        return m

    left, right = circle(432), circle(592)
    lens = ImageChops.multiply(left, right)
    for mask, color in ((left, BLUE), (right, ORANGE), (lens, INK)):
        layer = Image.new("RGBA", (s, s), color + (255,))
        layer.putalpha(ImageChops.multiply(mask, plate))
        img.alpha_composite(layer)
    return img.resize((1024, 1024), Image.LANCZOS)


def menubar_mask(alert: bool) -> Image.Image:
    """Маска 8× для иконки 22×18 pt: два кольца, пересечение залито."""
    k = 8
    w, h = 22 * k, 18 * k
    rad, dist, stroke = 7.3 * k, 5.6 * k, 1.75 * k
    cy = h / 2
    cx1, cx2 = w / 2 - dist / 2, w / 2 + dist / 2

    def disc(cx: float, rr: float) -> Image.Image:
        m = Image.new("L", (w, h), 0)
        ImageDraw.Draw(m).ellipse([cx - rr, cy - rr, cx + rr, cy + rr], fill=255)
        return m

    ring1 = ImageChops.subtract(disc(cx1, rad), disc(cx1, rad - stroke))
    ring2 = ImageChops.subtract(disc(cx2, rad), disc(cx2, rad - stroke))
    lens = ImageChops.multiply(disc(cx1, rad), disc(cx2, rad))
    mask = ImageChops.lighter(ImageChops.lighter(ring1, ring2), lens)

    if alert:
        # значок «!» в правом нижнем углу, с вырезом вокруг — читается на любом фоне
        bx, by, br = w - 4.6 * k, h - 4.6 * k, 4.4 * k
        cut = Image.new("L", (w, h), 0)
        ImageDraw.Draw(cut).ellipse([bx - br - 1.3 * k, by - br - 1.3 * k, bx + br + 1.3 * k, by + br + 1.3 * k], fill=255)
        mask = ImageChops.subtract(mask, cut)
        badge = Image.new("L", (w, h), 0)
        bd = ImageDraw.Draw(badge)
        bd.ellipse([bx - br, by - br, bx + br, by + br], fill=255)
        bar = 1.0 * k
        bd.rounded_rectangle([bx - bar / 2, by - 2.9 * k, bx + bar / 2, by + 0.8 * k], bar / 2, fill=0)
        bd.ellipse([bx - bar * 0.6, by + 1.6 * k, bx + bar * 0.6, by + 2.8 * k], fill=0)
        mask = ImageChops.lighter(mask, badge)
    return mask


def template(mask: Image.Image, size: tuple) -> Image.Image:
    """Шаблонная картинка: чёрная, форма — в прозрачности. Цвет под тему подставит macOS."""
    m = mask.resize(size, Image.LANCZOS)
    img = Image.new("RGBA", size, (0, 0, 0, 255))
    img.putalpha(m)
    return img


def main() -> None:
    icon = app_icon()
    iconset = RES / "AppIcon.iconset"
    iconset.mkdir(parents=True, exist_ok=True)
    for old in iconset.glob("*.png"):
        old.unlink()
    for px in (16, 32, 128, 256, 512):
        icon.resize((px, px), Image.LANCZOS).save(iconset / f"icon_{px}x{px}.png")
        icon.resize((px * 2, px * 2), Image.LANCZOS).save(iconset / f"icon_{px}x{px}@2x.png")

    for name, alert in (("MenuBarIcon", False), ("MenuBarIconAlert", True)):
        mask = menubar_mask(alert)
        template(mask, (22, 18)).save(RES / f"{name}.png")
        template(mask, (44, 36)).save(RES / f"{name}@2x.png")
    print("готово:", iconset, RES / "MenuBarIcon.png")


if __name__ == "__main__":
    main()
