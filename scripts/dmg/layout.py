"""Finder layout. Evaluated by dmgbuild on the packaging Mac only."""

from pathlib import Path

app = Path(defines["app"])
files = [(str(app), "Thinspace.app")]
symlinks = {"Applications": "/Applications"}
# Let Finder honor the user’s extension setting. Changing FinderInfo on
# Thinspace.app after signing would invalidate strict signature checks.
icon = str(app / "Contents" / "Resources" / "AppIcon.icns")
background = defines["background"]
format = "UDZO"
# On macOS 27 the 32-point title bar counts towards the window height.
# Leave the lower 56 points of water free for Finder's optional bars.
window_rect = ((220, 150), (768, 544))
icon_size = 128
text_size = 14
icon_locations = {"Thinspace.app": (220, 222), "Applications": (548, 222)}
