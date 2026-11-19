#!/usr/bin/env python3
"""Prune only superseded Draw3D images proven unmapped by Trackmania."""
# Accepted limitations: a game started after the /proc PID enumeration, and
# processes hidden by a /proc `hidepid` mount, are not seen by the scan.
import os
from pathlib import Path
import re
import stat
import sys

IMAGE = re.compile(r"draw3d_[0-9a-f]{4}_[0-9a-f]{8}\.dll\Z")


def is_trackmania(process):
    # Do not classify a process with an unreadable cmdline as unrelated:
    # Proton can name the main game thread something other than Trackmania.exe.
    argv0 = (process / "cmdline").read_bytes().split(b"\0", 1)[0]
    if not argv0:
        argv0 = (process / "comm").read_bytes().rstrip(b"\n")
    name = argv0.replace(b"\\", b"/").rsplit(b"/", 1)[-1].lower()
    return name in (b"trackmania", b"trackmania.exe")


def file_identity(info):
    return (os.major(info.st_dev), os.minor(info.st_dev), info.st_ino)


def mapped_images(proc_root):
    """Return mapped identities and basenames, or raise if the scan is incomplete."""
    files, names = set(), set()
    for process in proc_root.iterdir():
        if not process.name.isdecimal():
            continue
        try:
            if not is_trackmania(process):
                continue
        except FileNotFoundError:
            if not process.exists():
                continue  # A process that exited cannot still pin an image.
            raise
        maps = (process / "maps").read_bytes()
        if not maps.strip():
            raise ValueError(f"Empty maps for PID {process.name}")
        for line in maps.splitlines():
            fields = line.split(None, 5)
            if len(fields) < 5:
                raise ValueError(f"Invalid maps entry for PID {process.name}")
            major, minor = (int(part, 16) for part in fields[3].split(b":"))
            inode = int(fields[4])
            path = fields[5].removesuffix(b" (deleted)") if len(fields) == 6 else b""
            if path:
                # Overlayfs can report different device/inode pairs for the
                # same file. Keep same-named copies even across Wine prefixes.
                names.add(os.path.basename(path).lower())
            if inode and (major or minor):
                files.add((major, minor, inode))
            elif path.startswith(b"/"):
                # No usable identity in maps. Resolve the file in the mapper's
                # filesystem view, or leave pruning disabled if stat fails.
                if fields[5] != path:
                    raise ValueError(f"Missing identity for deleted mapping in PID {process.name}")
                path = os.fsdecode(path.replace(b"\\012", b"\n"))
                files.add(file_identity((process / "root" / path.lstrip("/")).stat()))
    return files, names


def prune(bin_dir, current, proc_root=Path("/proc")):
    try:
        candidates = {}
        for image in sorted(bin_dir.iterdir()):
            if image.name == current or not IMAGE.fullmatch(image.name):
                continue
            info = image.lstat()
            if stat.S_ISREG(info.st_mode):
                candidates[image] = file_identity(info)
        if not candidates:
            return
        files, names = mapped_images(proc_root)
    except (OSError, ValueError) as error:
        print(f"Keeping superseded Draw3D DLLs: could not establish mapping status ({error})")
        return
    for image, identity in candidates.items():
        # Re-stat just before unlink: a path replaced during the scan is retained.
        try:
            fresh = file_identity(image.lstat())
        except OSError as error:
            print(f"Keeping {image.name}: could not re-check it ({error})")
            continue
        if fresh == identity and fresh not in files and os.fsencode(image.name) not in names:
            image.unlink()
            print(f"Pruned unmapped Draw3D DLL: {image.name}")


if __name__ == "__main__":
    prune(Path(sys.argv[1]), sys.argv[2])
