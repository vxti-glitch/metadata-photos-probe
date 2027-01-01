#!/usr/bin/env python3
"""editor-screen-control.py · Python 3 · generate a local metadata-free RGB test image."""
from hashlib import shake_256
from pathlib import Path
import struct
import zlib


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def generate():
    # One unfiltered byte per row followed by RGB pixels. The material is
    # deterministic and synthetic. No files or personal data are read.
    width, height = 1125, 2436
    stride = width * 3
    random_rows = 569
    blocks = shake_256(b"editor synthetic screen content").digest(random_rows * stride)
    raw = b"".join(b"\0" + blocks[i:i + stride] for i in range(0, len(blocks), stride))
    compressed = zlib.compress(raw + bytes((height - random_rows) * (stride + 1)), 6)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    # 472 IDAT records with the last six bytes separate. Different zlib
    # builds may choose different compression ratios. Keep the same count.
    stop = len(compressed) - 6
    if 470 * 4096 < stop <= 471 * 4096:
        offsets = [i * 4096 for i in range(471)] + [stop]
    else:
        offsets = [i * stop // 471 for i in range(472)]
    parts = [chunk(b"IDAT", compressed[a:b]) for a, b in zip(offsets, offsets[1:])]
    parts.append(chunk(b"IDAT", compressed[stop:]))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + b"".join(parts) + chunk(b"IEND", b"")


if __name__ == "__main__":
    out = Path(__file__).resolve().parents[1] / "build/editor/evidence/readback/screen-source.png"
    with out.open("xb") as destination:
        destination.write(generate())
