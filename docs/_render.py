"""Render docs/tapguard_requirements.html to PNG and JPEG."""
from pathlib import Path
from playwright.sync_api import sync_playwright

here = Path(__file__).parent
html = here / "tapguard_requirements.html"
png = here / "tapguard_requirements.png"
jpeg = here / "tapguard_requirements.jpg"

url = html.resolve().as_uri()

with sync_playwright() as p:
    browser = p.chromium.launch()
    ctx = browser.new_context(viewport={"width": 1600, "height": 1800},
                              device_scale_factor=2)  # 2x for crisp PNG
    page = ctx.new_page()
    page.goto(url, wait_until="networkidle")
    page.wait_for_timeout(500)  # let any web fonts settle
    page.screenshot(path=str(png), full_page=True)
    print(f"wrote {png}")

    # JPEG — same render, lower DPR (1x is enough for JPEG) for a smaller file.
    ctx2 = browser.new_context(viewport={"width": 1600, "height": 1800},
                               device_scale_factor=1)
    page2 = ctx2.new_page()
    page2.goto(url, wait_until="networkidle")
    page2.wait_for_timeout(500)
    page2.screenshot(path=str(jpeg), full_page=True, type="jpeg", quality=92)
    print(f"wrote {jpeg}")

    browser.close()
