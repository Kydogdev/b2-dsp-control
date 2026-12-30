"""Build-time assets: the app icons (packaging/build/sixten.ico for Windows, sixten.icns for
macOS) and the Windows version resource (packaging/build/version_info.txt). Pure Python, no
image libraries needed."""

from __future__ import annotations

import math
import struct
import sys
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "build"
sys.path.insert(0, str(HERE.parent))
import sixten  # noqa: E402


def png(size: int) -> bytes:
    """A dark rounded square with a blue control-knob ring and pointer."""
    bg, ring, dot = (26, 31, 38), (77, 163, 255), (255, 255, 255)
    c = (size - 1) / 2
    rows = []
    for y in range(size):
        row = bytearray([0])
        for x in range(size):
            # rounded-square mask (corner radius 22%)
            r = size * 0.22
            dx = max(abs(x - c) - (c - r), 0)
            dy = max(abs(y - c) - (c - r), 0)
            inside = math.hypot(dx, dy) <= r
            col, a = bg, 255 if inside else 0
            d = math.hypot(x - c, y - c) / c
            ang = math.degrees(math.atan2(y - c, x - c))
            # knob ring with a gap at the bottom, like a volume scale
            if 0.62 <= d <= 0.80 and not (55 < ang < 125):
                col = ring
            # pointer: a thick line from the centre towards "2 o'clock"
            ex, ey = c + math.cos(math.radians(-50)) * c * 0.48, c + math.sin(math.radians(-50)) * c * 0.48
            vx, vy = ex - c, ey - c
            t = max(0.0, min(1.0, ((x - c) * vx + (y - c) * vy) / (vx * vx + vy * vy)))
            if math.hypot(x - (c + t * vx), y - (c + t * vy)) <= max(1.0, size * 0.055):
                col = dot
            row += bytes([*col, a])
        rows.append(bytes(row))
    raw = b"".join(rows)

    def chunk(t: bytes, d: bytes) -> bytes:
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def ico(sizes=(16, 24, 32, 48, 64, 128, 256)) -> bytes:
    images = [png(s) for s in sizes]
    head = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries, data = b"", b""
    for s, img in zip(sizes, images):
        entries += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(img), offset + len(data))
        data += img
    return head + entries + data


def icns() -> bytes:
    """macOS icon: PNG images tagged ic07/ic08/ic09 (128, 256 and 512 px)."""
    body = b""
    for tag, s in ((b"ic07", 128), (b"ic08", 256), (b"ic09", 512)):
        img = png(s)
        body += tag + struct.pack(">I", 8 + len(img)) + img
    return b"icns" + struct.pack(">I", 8 + len(body)) + body


def version_info(v: str) -> str:
    parts = [int(p) for p in (v.split(".") + ["0", "0", "0"])[:4]]
    t = tuple(parts)
    return f"""VSVersionInfo(
  ffi=FixedFileInfo(filevers={t}, prodvers={t}, mask=0x3f, flags=0x0, OS=0x40004, fileType=0x1, subtype=0x0, date=(0, 0)),
  kids=[
    StringFileInfo([StringTable('040904B0', [
      StringStruct('CompanyName', 'SixTen DSP Control contributors'),
      StringStruct('FileDescription', '{sixten.APP_NAME}'),
      StringStruct('FileVersion', '{v}'),
      StringStruct('ProductName', '{sixten.APP_NAME}'),
      StringStruct('ProductVersion', '{v}'),
      StringStruct('LegalCopyright', 'MIT licence; use at your own risk. Distributed with the permission of B2 Audio.')])]),
    VarFileInfo([VarStruct('Translation', [1033, 1200])])
  ]
)
"""


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    (OUT / "sixten.ico").write_bytes(ico())
    (OUT / "sixten.icns").write_bytes(icns())
    (OUT / "version_info.txt").write_text(version_info(sixten.__version__), encoding="utf-8")
    (OUT / "sixten.png").write_bytes(png(256))  # for checking the icon by eye
    print(f"assets for {sixten.APP_NAME} {sixten.__version__} written to {OUT}")
