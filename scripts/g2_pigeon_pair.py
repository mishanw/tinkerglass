#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Identify the reviewed OpenDJI 8ba0a59 pair, independent of filenames."""
import argparse
import hashlib
from pathlib import Path

EXPECTED = {
    "pigeon_iq_tx": "ba95cf42198cc15c1703d54d0626e09c64cec4af26949f15a99f769c47ae3f29",
    "pigeon_rta7_hook.bin": "3b81cc2570af93e64e874a1039ba5fa28e6c591a1b354ba7e2202be11b41bf8f",
}


def read(path):
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ValueError(f"need nonempty regular file {path}")
    return path.read_bytes()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def check(folder, cp=None):
    pair = {name: read(folder / name) for name in EXPECTED}
    for name, expected in EXPECTED.items():
        actual = digest(pair[name])
        if actual != expected:
            raise ValueError(f"{name} differs from reviewed pair, SHA256 {actual}")
    if cp is None:
        return
    image = read(cp)
    if image.count(pair["pigeon_rta7_hook.bin"]) != 1:
        raise ValueError("CP must contain exactly one copy of the reviewed hook")
    return digest(image)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--cp", type=Path)
    parser.add_argument("--receipt", action="store_true", help="emit device SHA-256 checksums")
    args = parser.parse_args()
    try:
        cp_hash = check(args.folder, args.cp)
        if args.receipt:
            if not cp_hash:
                parser.error("--receipt requires --cp")
            print(EXPECTED["pigeon_iq_tx"], "pigeon_iq_tx", sep="  ")
            print(cp_hash, "cp_volatile.img", sep="  ")
        else:
            print("Reviewed sender and hook match" + (f", one hook in CP SHA256 {cp_hash}" if cp_hash else ""))
    except (OSError, ValueError) as e:
        parser.error(str(e))
