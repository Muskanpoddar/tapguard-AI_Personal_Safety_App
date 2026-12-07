"""Preview the splash logo composited over the splash gradient."""
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets" / "images"
OUT = ROOT / "docs" / "tapguard_logo_preview.png"

logo = Image.open(ASSETS / "tapguard_logo_splash.png").convert("RGBA")
print(f"logo size: {logo.size}")

# Compose over a sample splash gradient background
from docs._gen_logo import gradient, PRIMARY, PRIMARY_2
bg = gradient((512, 1024), PRIMARY, PRIMARY_2, angle=135).convert("RGBA")

# Centre the logo on the bg
ox = (bg.width - logo.width) // 2
oy = (bg.height - logo.height) // 2
bg.paste(logo, (ox, oy), logo)
bg.save(OUT, "PNG", optimize=True)
print(f"wrote {OUT}")
