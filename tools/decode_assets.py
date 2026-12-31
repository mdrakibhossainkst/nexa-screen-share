#!/usr/bin/env python3
"""Binary assets (icons, logo, developer photo) are stored in the repo as
base64 text files (*.b64) so the whole repository stays text-only.
Run this before building to restore the real binary files."""
import base64
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
count = 0
for b64 in root.rglob("*.b64"):
    if "build" in b64.parts:
        continue
    target = b64.with_suffix("")  # strip .b64
    data = base64.b64decode(b64.read_text().strip())
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
    b64.unlink()
    count += 1
    print(f"decoded {target.relative_to(root)} ({len(data)} bytes)")
print(f"{count} assets decoded")
sys.exit(0)
