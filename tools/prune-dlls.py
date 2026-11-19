#!/usr/bin/env python3
"""Prune only superseded Draw3D images proven unmapped by Trackmania."""
import os
from pathlib import Path
import re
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
    """Return mapped file identities, or raise if the scan is incomplete."""
    files = set()
    for process in proc_root.iterdir():
        if not process.name.isdecimal():
            continue
        try:
            if not is_trackmania(process):
                continue
            maps = (process / "maps").read_bytes()
            if not maps.strip() and process.exists():
                raise ValueError(f"Empty maps for PID {process.name}")
        except FileNotFoundError:
            if not process.exists():
                continue  # A process that exited cannot still pin an image.
            raise
        for line in maps.splitlines():
            fields = line.split(None, 5)
            if len(fields) < 5:
                raise ValueError(f"Invalid maps entry for PID {process.name}")
            major, minor = (int(part, 16) for part in fields[3].split(b":"))
            inode = int(fields[4])
            if inode and (major or minor):
                files.add((major, minor, inode))
            elif len(fields) == 6 and fields[5].startswith(b"/"):
                # No usable identity in maps. Resolve any file-backed pathname
                # in the mapper's filesystem view, or leave pruning disabled.
                path = fields[5]
                if path.endswith(b" (deleted)"):
                    raise ValueError(f"Missing identity for deleted mapping in PID {process.name}")
                path = os.fsdecode(path.replace(b"\\012", b"\n"))
                files.add(file_identity((process / "root" / path.lstrip("/")).stat()))
    return files


def prune(bin_dir, current, proc_root=Path("/proc")):
    candidates = sorted(p for p in bin_dir.iterdir() if p.name != current
                        and IMAGE.fullmatch(p.name) and p.is_file() and not p.is_symlink())
    if not candidates:
        return
    try:
        files = mapped_images(proc_root)
    except (OSError, ValueError) as error:
        print(f"Keeping superseded Draw3D DLLs: could not establish mapping status ({error})")
        return
    for image in candidates:
        if file_identity(image.stat()) not in files:
            image.unlink()
            print(f"Pruned unmapped Draw3D DLL: {image.name}")


if __name__ == "__main__":
    prune(Path(sys.argv[1]), sys.argv[2])
