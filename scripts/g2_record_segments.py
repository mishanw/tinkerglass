# SPDX-License-Identifier: AGPL-3.0-or-later
"""Keep re-arming the existing G2 FM mirror. Every connection is a separate file."""
import argparse
import json
import shutil
import socket
import time
from pathlib import Path


def capture(port, directory, seconds, connect=socket.create_connection):
    directory.mkdir(parents=True, exist_ok=False)
    if shutil.disk_usage(directory).free < 16_000_000 * (seconds + 1):
        raise SystemExit("Insufficient disk space")
    deadline = time.monotonic() + seconds
    total = 0
    with (directory / "receive.jsonl").open("x") as trace:
        def mark(event, segment, size):
            row = dict(event=event, segment=segment, bytes=size,
                       utc_ns=time.time_ns(), monotonic_ns=time.monotonic_ns())
            print(json.dumps(row), file=trace, flush=True)
            print(json.dumps(row), flush=True)

        segment = 0
        while time.monotonic() < deadline:
            segment += 1
            size = 0
            end = "deadline"
            try:
                stream = connect(("127.0.0.1", port), timeout=1)
            except OSError as exc:
                end = f"connect_error:{exc.errno}"
            else:
                with stream:
                    stream.settimeout(1)
                    with (directory / f"segment-{segment:04d}.s8").open("xb") as out:
                        last_report = time.monotonic()
                        while time.monotonic() < deadline:
                            try:
                                data = stream.recv(262144)
                            except OSError as exc:
                                end = f"receive_error:{exc.errno}"
                                break
                            if not data:
                                end = "eof"
                                break
                            if size == 0:
                                mark("first_bytes", segment, 0)
                            out.write(data)
                            size += len(data)
                            if time.monotonic() - last_report >= 1:
                                out.flush()
                                mark("receiving", segment, size)
                                last_report = time.monotonic()
            total += size
            mark(end, segment, size)
            if size == 0:
                time.sleep(0.2)
        mark("session_end", None, total)
    if not total:
        raise SystemExit("No FM bytes received")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port", type=int)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--seconds", type=int, choices=range(1,181), default=45, metavar="1..180")
    args = parser.parse_args()
    capture(args.port, args.directory, args.seconds)
