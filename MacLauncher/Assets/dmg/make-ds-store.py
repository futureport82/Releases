#!/usr/bin/env python3
"""Writes Assets/dmg/DS_Store: Finder's layout for the launcher DMG window (size, background, icon positions).

build-launcher.sh copies it into every DMG, so building needs nothing but macOS. Rerun this only after changing
the background or the layout. Needs the ds_store and mac_alias packages (pip install ds_store mac_alias), and
mounts a small scratch disk image to point the background at. Run from MacLauncher:
    python3 Assets/dmg/make-ds-store.py
The volume and app names must match build-launcher.sh.
"""
import os, plistlib, shutil, subprocess, tempfile, time
from ds_store import DSStore
from mac_alias import Alias

VOL = "Futureport '82"
APP = "Futureport82 Launcher.app"
WIDTH, HEIGHT = 640, 400
ICONS = {APP: (160, 205), "Applications": (480, 205)}

work = tempfile.mkdtemp()
src = os.path.join(work, "src")
os.makedirs(os.path.join(src, APP, "Contents"))
os.makedirs(os.path.join(src, ".background"))
os.symlink("/Applications", os.path.join(src, "Applications"))
subprocess.run(["tiffutil", "-cathidpicheck", "Assets/dmg/background.png", "Assets/dmg/background@2x.png",
                "-out", os.path.join(src, ".background", "background.tiff")], check=True, capture_output=True)
img = os.path.join(work, "layout.dmg")
subprocess.run(["hdiutil", "create", "-quiet", "-volname", VOL, "-srcfolder", src, "-fs", "HFS+", "-format", "UDRW",
                "-size", "20m", img], check=True)
out = subprocess.run(["hdiutil", "attach", "-nobrowse", "-noautoopen", "-plist", img], check=True, capture_output=True)
mount = next(e["mount-point"] for e in plistlib.loads(out.stdout)["system-entities"] if "mount-point" in e)
try:
    bg = Alias.for_file(os.path.join(mount, ".background", "background.tiff"))
    with DSStore.open(os.path.join(mount, ".DS_Store"), "w+") as d:
        left, top = 200, 120
        d["."]["bwsp"] = {
            "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False, "ShowPathbar": False,
            "ShowSidebar": False, "SidebarWidth": 0, "ContainerShowSidebar": False, "PreviewPaneVisibility": False,
            "WindowBounds": "{{%d, %d}, {%d, %d}}" % (left, top, WIDTH, HEIGHT),
        }
        d["."]["vSrn"] = ("long", 1)
        d["."]["icvp"] = {
            "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": bg.to_bytes(),
            "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
            "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "arrangeBy": "none",
            "showIconPreview": True, "showItemInfo": False, "labelOnBottom": True, "textSize": 13.0, "iconSize": 96.0,
            "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        }
        for name, (x, y) in ICONS.items():
            d[name]["Iloc"] = (x, y)
    shutil.copy(os.path.join(mount, ".DS_Store"), "Assets/dmg/DS_Store")
finally:
    for _ in range(5):
        if subprocess.run(["hdiutil", "detach", "-quiet", mount]).returncode == 0:
            break
        time.sleep(1)
    shutil.rmtree(work)
print("Wrote Assets/dmg/DS_Store")
