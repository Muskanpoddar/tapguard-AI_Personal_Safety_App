"""Generate TapGuard logo assets — clean hand-tuned vertex shield.

Produces:
  assets/images/tapguard_logo.png            (1024x1024, master icon)
  assets/images/tapguard_logo_splash.png     (512x512, splash variant)
  android/app/src/main/res/mipmap-*/ic_launcher.png  (Android mipmap densities)
"""
from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets" / "images"
RES = ROOT / "android" / "app" / "src" / "main" / "res"

# ── Palette ───────────────────────────────────────────────────────────
PRIMARY   = (91, 75, 227)     # #5B4BE3
PRIMARY_2 = (139, 123, 240)   # #8B7BF0
DEEP      = (60, 44, 200)     # #3C2CC8
WHITE     = (255, 255, 255)


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def gradient(size, c1=PRIMARY, c2=PRIMARY_2, angle=135):
    w, h = size
    img = Image.new("RGB", (w, h))
    px = img.load()
    rad = math.radians(angle)
    dx, dy = math.cos(rad), math.sin(rad)
    pts = [(-w/2, -h/2), (w/2, -h/2), (-w/2, h/2), (w/2, h/2)]
    projs = [p[0]*dx + p[1]*dy for p in pts]
    pmin, pmax = min(projs), max(projs)
    span = pmax - pmin or 1
    for y in range(h):
        for x in range(w):
            p = (x - w/2)*dx + (y - h/2)*dy
            t = (p - pmin) / span
            px[x, y] = lerp(c1, c2, max(0.0, min(1.0, t)))
    return img


def shield_vertices(cx, cy, w, h):
    """Hand-tuned shield outline with a sharp bottom point.

    The bottom half uses a parabolic curve from the side to the
    point so the tip looks sharp rather than rounded.
    """
    raw = [
        # ── Top edge — flat with rounded corners
        (-0.55, -1.00),
        (-0.30, -1.00),
        ( 0.00, -1.00),
        ( 0.30, -1.00),
        ( 0.55, -1.00),

        # ── Top-right rounded corner
        ( 0.78, -0.88),
        ( 0.93, -0.62),
        ( 1.00, -0.28),

        # ── Right edge straight down (short)
        ( 1.00,  0.10),

        # ── Parabolic taper to bottom point (sharper than before)
        ( 0.92,  0.22),
        ( 0.85,  0.35),
        ( 0.72,  0.50),
        ( 0.55,  0.65),
        ( 0.38,  0.78),
        ( 0.20,  0.90),
        ( 0.08,  0.97),
        ( 0.00,  1.00),  # ← bottom point

        # ── Left side mirror
        (-0.08,  0.97),
        (-0.20,  0.90),
        (-0.38,  0.78),
        (-0.55,  0.65),
        (-0.72,  0.50),
        (-0.85,  0.35),
        (-0.92,  0.22),
        (-1.00,  0.10),

        # ── Top-left corner
        (-1.00, -0.28),
        (-0.93, -0.62),
        (-0.78, -0.88),
    ]
    return [(cx + nx * w / 2, cy + ny * h / 2) for nx, ny in raw]


def shield_image(size, cx, cy, w, h, fill=WHITE):
    """Return RGBA image of the shield silhouette."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    pts = shield_vertices(cx, cy, w, h)
    d.polygon(pts, fill=fill)
    return img


def add_check(canvas_img, cx, cy, mark_r):
    """Draw the inner purple ring + white disc + checkmark."""
    d = ImageDraw.Draw(canvas_img)
    d.ellipse(
        [cx - mark_r, cy - mark_r, cx + mark_r, cy + mark_r],
        fill=DEEP,
    )
    inner_r = mark_r * 0.78
    d.ellipse(
        [cx - inner_r, cy - inner_r, cx + inner_r, cy + inner_r],
        fill=WHITE,
    )
    cw = max(int(mark_r * 0.14), 2)
    p1 = (cx - mark_r * 0.40, cy + mark_r * 0.02)
    p2 = (cx - mark_r * 0.08, cy + mark_r * 0.32)
    p3 = (cx + mark_r * 0.44, cy - mark_r * 0.30)
    d.line([p1, p2], fill=DEEP, width=cw, joint="curve")
    d.line([p2, p3], fill=DEEP, width=cw, joint="curve")


def render_master(size: int) -> Image.Image:
    """Rounded gradient tile + shield + check (app-icon style)."""
    img = gradient((size, size), PRIMARY, PRIMARY_2, angle=135).convert("RGBA")
    s = size

    # Soft halo at top
    halo = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    hd = ImageDraw.Draw(halo)
    hd.ellipse([s * 0.05, -s * 0.10, s * 0.95, s * 0.65],
               fill=(255, 255, 255, 60))
    halo = halo.filter(ImageFilter.GaussianBlur(radius=s * 0.10))
    img = Image.alpha_composite(img, halo)

    cx, cy = s / 2, s / 2 + s * 0.01
    sw = s * 0.46
    sh = s * 0.54

    # Shield shadow
    shadow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.polygon(shield_vertices(cx, cy + s * 0.012, sw, sh),
               fill=(0, 0, 0, 90))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=s * 0.025))
    img = Image.alpha_composite(img, shadow)

    # Shield body
    img = Image.alpha_composite(img, shield_image(s, cx, cy, sw, sh, fill=WHITE))

    # Inner check ring
    mark_r = s * 0.165
    add_check(img, cx, cy - s * 0.005, mark_r)

    # Apply rounded-square mask
    mask = Image.new("L", (s, s), 0)
    md = ImageDraw.Draw(mask)
    md.rounded_rectangle([0, 0, s, s], radius=int(s * 0.22), fill=255)
    out = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    out.paste(img, (0, 0), mask)
    return out


def render_splash_logo(size: int) -> Image.Image:
    """Transparent variant for splash (no outer tile)."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    s = size
    cx, cy = s / 2, s / 2

    # Soft white glow
    glow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.polygon(shield_vertices(cx, cy, s * 0.50, s * 0.58),
               fill=(255, 255, 255, 90))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=s * 0.05))
    img = Image.alpha_composite(img, glow)

    img = Image.alpha_composite(
        img, shield_image(s, cx, cy, s * 0.46, s * 0.54, fill=WHITE))

    mark_r = s * 0.165
    add_check(img, cx, cy - s * 0.005, mark_r)
    return img


def write_at(out_path: Path, size: int, render):
    img = render(size)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(out_path, "PNG", optimize=True)
    print(f"  wrote {out_path.relative_to(ROOT)}  ({size}x{size})")


def main():
    print("Generating TapGuard logo…")
    write_at(ASSETS / "tapguard_logo.png", 1024, render_master)
    write_at(ASSETS / "tapguard_logo_splash.png", 512, render_splash_logo)
    sizes = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    for folder, sz in sizes.items():
        write_at(RES / f"mipmap-{folder}" / "ic_launcher.png", sz, render_master)
    print("Done.")


if __name__ == "__main__":
    main()
