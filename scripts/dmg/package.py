"""Create a two-icon Finder window, then validate the actual compressed disk image."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys

import dmgbuild
from ds_store import DSStore

ICONS = {"ICHOR.app": (168, 230), "Applications": (492, 230)}
# 660 x 400 pt background plus the Finder title bar.
WINDOW = ((200, 120), (660, 432))


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_volume(root, art, app):
    visible = {entry.name for entry in root.iterdir() if not entry.name.startswith(".")}
    require(visible == ICONS.keys(), f"Unexpected Finder contents: {visible}")
    require(os.readlink(root / "Applications") == "/Applications", "Broken Applications link")
    require((root / ".background.tiff").read_bytes() == art.read_bytes(), "Wrong artwork")
    with DSStore.open(str(root / ".DS_Store"), "r") as store:
        view = store["."]["icvp"]
        require(view["backgroundType"] == 2 and store["."]["pBBk"], "Missing background")
        require(view["iconSize"] == 108 and view["textSize"] == 13 and view["labelOnBottom"],
                "Finder labels would not align with the artwork")
        bounds = "{{%d, %d}, {%d, %d}}" % (WINDOW[0] + WINDOW[1])
        require(store["."]["bwsp"]["WindowBounds"] == bounds, "Wrong Finder window size")
        for name, point in ICONS.items():
            require(store[name]["Iloc"] == point, f"Wrong position for {name}")

    bundle = root / "ICHOR.app"
    require(not bundle.is_symlink(), "Expected an app bundle")
    subprocess.run(["diff", "-qr", app, bundle], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", bundle], check=True)
    binary = bundle / "Contents/MacOS/ICHOR"
    arch = subprocess.check_output(["lipo", "-archs", binary], text=True).strip()
    require(arch == "arm64", f"Expected Apple silicon, got {arch}")


def package(app, image, art):
    dmgbuild.build_dmg(str(image), "ICHOR", settings={
        "files": [str(app)],
        "format": "UDZO",
        "icon": str(app / "Contents/Resources/ICHOR.icns"),
        "symlinks": {"Applications": "/Applications"},
        "background": str(art),
        "icon_locations": ICONS,
        "window_rect": WINDOW,
        "icon_size": 108,
        "text_size": 13,
        "default_view": "icon-view",
    }, lookForHiDPI=False)
    subprocess.run(["hdiutil", "verify", "-quiet", image], check=True)
    result = subprocess.check_output(["hdiutil", "attach", "-readonly", "-nobrowse",
                                      "-noautoopen", "-plist", image])
    mounts = [item for item in plistlib.loads(result)["system-entities"] if "mount-point" in item]
    try:
        require(len(mounts) == 1, "Expected a single ICHOR volume")
        check_volume(Path(mounts[0]["mount-point"]), art, app)
    finally:
        for item in mounts:
            subprocess.run(["hdiutil", "detach", item["dev-entry"]], check=True)


if __name__ == "__main__":
    package(*(Path(arg).resolve() for arg in sys.argv[1:]))
