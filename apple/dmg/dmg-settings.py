# Luna's DMG, as dmgbuild lays it out: what is on the volume, and the Finder
# window it opens on. dmgbuild writes Finder's .DS_Store itself, with no Finder
# or AppleScript, so the same layout comes out of CI's runner and the Mac.
#
# scripts/notch/release.sh runs it (dmgbuild -s apple/dmg/dmg-settings.py) with:
#   -D app=…      the notarized, stapled Luna.app
#   -D icon=…     the volume icon, made from AppIcon.appiconset (Eclipse) at build time
#   -D dmg_dir=…  this folder, where background.tiff is
#
# The window and the icons sit where docs/design/dmg/dmg-background.html draws
# their arc and their name ledges (its #layout block); background.tiff is that
# page, exported by scripts/notch/export-dmg-background.py, never hand-edited.
# Change the page's layout and this file together: scripts/release/dmg.test.mjs
# fails when they disagree.
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild's -D values)
volume_icon = defines["icon"]  # noqa: F821
dmg_dir = defines["dmg_dir"]  # noqa: F821

volume_name = "Luna"

# What release.sh made with hdiutil before: LZFSE-compressed, on APFS.
format = "ULFO"
filesystem = "APFS"

files = [app]
symlinks = {"Applications": "/Applications"}

icon = volume_icon
background = os.path.join(dmg_dir, "background.tiff")

# The window's content is the background's 660 × 400 points. Finder's bounds
# are the whole window, its title bar included (32 points, measured on macOS 27,
# with no toolbar), and their origin is the screen's bottom left: (420, 280)
# about centres it on a 14-inch MacBook's screen. Nothing but the picture and
# the two icons.
title_bar = 32
window_rect = ((420, 280), (660, 400 + title_bar))
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_status_bar = False
show_pathbar = False
show_tab_view = False
show_icon_preview = False
show_item_info = False

icon_size = 128
text_size = 12
label_pos = "bottom"
arrange_by = None

# Each icon's centre, in points from the window's top left.
icon_locations = {
    "Luna.app": (180, 200),
    "Applications": (480, 200),
}
