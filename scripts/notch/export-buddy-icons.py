#!/usr/bin/env python3
"""Exports the buddies' app and menu bar icons into apple/Luna/Assets.xcassets.

They are drawn by docs/design/icons/buddy-icons.html; headless Chrome opens it with
?export and the page hands back every file the asset catalog takes. Run it
after changing that page or a buddy's look in docs/design/animations/buddies.js:

    python3 scripts/notch/export-buddy-icons.py

It rewrites AppIcon.appiconset (Eclipse, the bundle's icon), the AppIcons
folder (AppIcon-<choice>, the running app's icons) and the Buddies folder
(each buddy's MenuBarIcon-<id>), and the site's Eclipse: its favicon,
home-screen icon, app icon and header mark (SITE). Nothing else.
"""
import base64
import functools
import html
import http.server
import json
import os
import re
import shutil
import subprocess
import sys
import threading

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APPLE = os.path.join(ROOT, "apple")
ASSETS = os.path.join(APPLE, "Luna", "Assets.xcassets")
CHROME = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
GENERATED = ("AppIcon.appiconset", "AppIcons", "Buddies")
# Written over in place, by their path in the repository.
SITE = ("site/src/app/icon.png", "site/src/app/apple-icon.png", "site/public/icon.png", "site/public/mark.png")


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def main():
    # The page loads buddies.js from the repository, so it is served from the root.
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=ROOT))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_address[1]}/docs/design/icons/buddy-icons.html?export"
    try:
        dom = subprocess.run(
            [CHROME, "--headless", "--disable-gpu", "--virtual-time-budget=30000", "--dump-dom", url],
            capture_output=True, text=True, check=True,
        ).stdout
    finally:
        server.shutdown()
    found = re.search(r'<pre id="export">(.*?)</pre>', dom, re.S)
    if not found:
        sys.exit("The page gave back no icons: open it with ?export in a browser and check the console.")
    files = json.loads(html.unescape(found.group(1)))
    for name in GENERATED:
        shutil.rmtree(os.path.join(ASSETS, name), ignore_errors=True)
    for rel, body in sorted(files.items()):
        if rel in SITE:
            path = os.path.join(ROOT, rel)
        elif rel.split("/")[0] in GENERATED:
            path = os.path.join(ASSETS, rel)
        else:
            sys.exit(f"Unexpected path from the page: {rel}")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as out:
            out.write(base64.b64decode(body["png"]) if "png" in body else body["text"].encode())
    print(f"{len(files) - len(SITE)} files written to apple/Luna/Assets.xcassets, {len(SITE)} to the site")


if __name__ == "__main__":
    main()
