#!/usr/bin/env python3
"""Exports the DMG window's background into apple/dmg/background.tiff.

It is drawn by docs/design/dmg/dmg-background.html; headless Chrome opens it with
?export (the bare 660 x 400 picture) and screenshots it at 1x and 2x, and
tiffutil joins the two into one Retina TIFF, which Finder picks from by the
screen. Run it after changing that page:

    python3 scripts/notch/export-dmg-background.py

It rewrites apple/dmg/background.tiff and nothing else. dmgbuild copies it onto
the volume (apple/dmg/dmg-settings.py); the TIFF is never hand-edited.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APPLE = os.path.join(ROOT, "apple")
PAGE = os.path.join(ROOT, "docs", "design", "dmg", "dmg-background.html")
OUT = os.path.join(APPLE, "dmg", "background.tiff")
CHROME = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")


def window_size():
    """The page's own size for the picture, from its #layout block."""
    with open(PAGE, encoding="utf-8") as f:
        found = re.search(r'<script type="application/json" id="layout">(.*?)</script>', f.read(), re.S)
    if not found:
        sys.exit("docs/design/dmg/dmg-background.html has no #layout block")
    return json.loads(found.group(1))["window"]


def pixel_size(png):
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", png], capture_output=True, text=True, check=True).stdout
    return [int(re.search(rf"{key}: (\d+)", out).group(1)) for key in ("pixelWidth", "pixelHeight")]


def screenshot(url, size, scale, png, profile):
    subprocess.run(
        [CHROME, "--headless", "--disable-gpu", "--hide-scrollbars", "--no-first-run", "--no-default-browser-check",
         f"--user-data-dir={profile}", f"--window-size={size[0]},{size[1]}", f"--force-device-scale-factor={scale}",
         "--virtual-time-budget=5000", f"--screenshot={png}", url],
        capture_output=True, check=True,
    )
    want = [size[0] * scale, size[1] * scale]
    got = pixel_size(png)
    if got != want:
        sys.exit(f"Chrome drew {got[0]} x {got[1]} pixels at {scale}x, not {want[0]} x {want[1]}")


def main():
    size = window_size()
    url = "file://" + urllib.request.pathname2url(PAGE) + "?export"
    work = tempfile.mkdtemp(prefix="luna-dmg-background-")
    try:
        # The names are what tiffutil records in each picture's description: fixed, so an unchanged page exports the same bytes.
        one, two = os.path.join(work, "background.png"), os.path.join(work, "background@2x.png")
        screenshot(url, size, 1, one, os.path.join(work, "chrome-1x"))
        screenshot(url, size, 2, two, os.path.join(work, "chrome-2x"))
        # The 2x at 144 dpi: the same 660 x 400 points, twice the pixels.
        subprocess.run(["sips", "-s", "dpiWidth", "144", "-s", "dpiHeight", "144", two], capture_output=True, check=True)
        tiff = os.path.join(work, "background.tiff")
        subprocess.run(["tiffutil", "-cathidpicheck", one, two, "-out", tiff], capture_output=True, check=True)
        os.makedirs(os.path.dirname(OUT), exist_ok=True)
        shutil.move(tiff, OUT)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"apple/dmg/background.tiff written: {size[0]} x {size[1]} points, 1x and 2x")


if __name__ == "__main__":
    main()
