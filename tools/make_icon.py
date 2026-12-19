#!/usr/bin/env python3
"""Generate the 1024x1024 app icon (pure stdlib PNG writer)."""
import struct
import zlib
from pathlib import Path

S = 1024
rows = []
for y in range(S):
    row = bytearray()
    row.append(0)  # filter type
    for x in range(S):
        r = int(18 + 40 * y / S)
        g = int(24 + 30 * y / S)
        b = int(48 + 90 * y / S)
        # Rounded-rect outline (shield-ish frame)
        in_frame = (212 <= x <= 812 and 172 <= y <= 852 and
                    (x < 248 or x > 776 or y < 208 or y > 816))
        # Letter H: two vertical bars + cross bar
        in_h = ((372 <= x <= 452 or 572 <= x <= 652) and 312 <= y <= 712) or \
               (372 <= x <= 652 and 472 <= y <= 552)
        if in_h:
            r, g, b = 255, 255, 255
        elif in_frame:
            r, g, b = 140, 200, 255
        row += bytes((r, g, b))
    rows.append(bytes(row))
raw = b"".join(rows)


def chunk(tag, data):
    c = struct.pack(">I", len(data)) + tag + data
    c += struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    return c


png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(raw, 6))
png += chunk(b"IEND", b"")

out = Path("HSigner/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
out.parent.mkdir(parents=True, exist_ok=True)
out.write_bytes(png)
print(f"wrote {out} ({len(png)} bytes)")
