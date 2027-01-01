# dmgbuild settings for the Nexa Screen Share DMG.
#
# Why dmgbuild instead of create-dmg: create-dmg styles the Finder window by
# driving Finder over AppleScript. On GitHub's macOS runners that AppleEvent
# is not authorised / silently no-ops, so the shipped DMG had no .DS_Store
# layout at all -- no background picture, default dark window. dmgbuild
# writes .DS_Store (and the background alias inside it) directly, with no
# Finder and no GUI session, so the layout is identical in CI and locally.
#
# Use (from the repo root):
#   tiffutil -cathidpicheck res/dmg-background.png res/dmg-background@2x.png \
#       -out /tmp/dmg-background.tiff
#   dmgbuild -s res/dmgbuild-settings.py \
#       -D app="path/to/Nexa Screen Share.app" \
#       -D background=/tmp/dmg-background.tiff \
#       "Nexa Screen Share" Nexa-Screen-Share-<version>-Mac-Universal.dmg
#
# The background TIFF carries the 1x (660x420) and 2x (1320x840) art so
# Retina Macs get the sharp version. Without -D background it falls back to
# the 1x PNG next to this file.

import os.path

application = defines["app"]  # noqa: F821 - injected by dmgbuild
appname = os.path.basename(application.rstrip("/"))

# .. Basics ...................................................................

format = "UDZO"  # zlib-compressed, same format create-dmg produced
filesystem = "HFS+"
files = [application]
symlinks = {"Applications": "/Applications"}
hide_extensions = [appname]

# Where to put the icons. These are icon CENTRES in window points and must
# stay in sync with res/dmg-background.png: the two cards are drawn around
# (170, 200) and (490, 200) so the 96pt icon and its label below both sit
# inside the card.
icon_locations = {appname: (170, 200), "Applications": (490, 200)}

# .. Window configuration ......................................................

# Fallback path is relative to the repo root (where the workflow runs).
background = defines.get("background", "res/dmg-background.png")  # noqa: F821
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
sidebar_width = 180
# ((x, y), (w, h)); y runs bottom-to-top. 660x420 matches the background art.
window_rect = ((200, 120), (660, 420))
default_view = "icon-view"
show_icon_preview = False

# .. Icon view configuration ...................................................

arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)
label_pos = "bottom"
text_size = 13
icon_size = 96
