"""Assemble a fresh HFS+ volume from app contents and public installer art."""
from pathlib import Path
import shutil
import subprocess
import sys
from ds_store import DSStore
from mac_alias import Alias, Bookmark
from mac_alias.bookmark import kBookmarkVolumePath, kBookmarkVolumeURL, URL


def run(*args):
    subprocess.run(args, check=True)


def layout(volume):
    # Resolve the background against the actual image's file IDs. The build
    # machine's temporary mount point must not enter Finder's bookmark.
    bg = str(volume / ".background.tiff")
    public_mount = "/Volumes/QuickAttach"
    alias = Alias.for_file(bg)
    alias.volume.posix_path = public_mount.encode()
    alias.target.folder_name = b"QuickAttach"
    bookmark = Bookmark.for_file(bg)
    toc = bookmark.tocs[0][1]
    toc[kBookmarkVolumePath] = public_mount
    toc[kBookmarkVolumeURL] = URL("file://" + public_mount)
    store = volume.parent / "layout"
    with DSStore.open(str(store), "w+") as d:
        d["."]["vSrn"] = ("long", 1)
        d["."]["icvl"] = (b"type", "icnv")
        d["."]["bwsp"] = dict(WindowBounds="{{180, 150}, {620, 360}}", ShowToolbar=False,
                               ShowSidebar=False, ContainerShowSidebar=False, ShowStatusBar=False,
                               ShowPathbar=False, ShowTabView=False, PreviewPaneVisibility=False)
        d["."]["icvp"] = dict(viewOptionsVersion=1, backgroundType=2,
                               backgroundImageAlias=alias.to_bytes(), arrangeBy="none",
                               iconSize=104.0, textSize=13.0, labelOnBottom=True,
                               showIconPreview=False, showItemInfo=False,
                               scrollPositionX=0.0, scrollPositionY=0.0)
        d["."]["pBBk"] = bookmark
        d["QuickAttach.app"]["Iloc"] = (158, 164)
        d["Applications"]["Iloc"] = (462, 164)
    content = store.read_bytes()
    target = volume / ".DS_Store"
    if len(content) > target.stat().st_size or str(volume).encode() in content:
        raise SystemExit("Invalid installer layout")
    with target.open("r+b") as f:
        f.write(content)
        f.truncate()
    run("SetFile", "-a", "C", volume)


def build(app, output):
    work = output.parent
    tree, mount, raw = work / "payload", work / "draft", work / "image.dmg"
    tree.mkdir()
    mount.mkdir()
    shutil.copytree(app, tree / "QuickAttach.app", copy_function=shutil.copy)
    shutil.copyfile(app / "Contents/Resources/QuickAttach.icns", tree / ".VolumeIcon.icns")
    (tree / "Applications").symlink_to("/Applications")
    (tree / ".DS_Store").write_bytes(bytes(32768))
    run("tiffutil", "-cathidpicheck", work / "install.png", work / "install@2x.png",
        "-out", tree / ".background.tiff")
    run("hdiutil", "makehybrid", "-quiet", "-hfs", "-hfs-volume-name", "QuickAttach",
        "-o", raw, tree)
    run("hdiutil", "attach", "-quiet", "-readwrite", "-nobrowse", "-noautoopen",
        "-mountpoint", mount, raw)
    try:
        # DiscRecording writes placeholder icon positions even inside the bundle.
        # Remove those Finder layout flags only on our new image's disposable copy.
        run("xattr", "-rd", "com.apple.FinderInfo", mount / "QuickAttach.app")
        layout(mount)
    finally:
        run("hdiutil", "detach", "-quiet", mount)
    run("hdiutil", "convert", "-quiet", "-format", "UDZO", "-imagekey", "zlib-level=9",
        "-o", output, raw)


if __name__ == "__main__":
    build(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
