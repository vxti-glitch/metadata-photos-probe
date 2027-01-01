# Python 3.12 · generate_fixtures.py · local Windows QA only
"""Deterministic engineering inputs generated offline. Never reads a camera roll."""

import argparse
import hashlib
import json
import shutil
import struct
import subprocess
from importlib.metadata import version
from pathlib import Path
from zlib import crc32

import imageio_ffmpeg
import piexif

ENGINE_SHA = "3256173f3f8bffd7df12227c68adf68025edb1832273a9530688a7bb1ed8edec"
FF = Path(imageio_ffmpeg.get_ffmpeg_exe()).resolve()


def digest(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def generate(directory):
    run = "fixtures"
    if digest(FF) != ENGINE_SHA:
        raise RuntimeError(
            "Review the local FFmpeg dependency before generating inputs."
        )
    base = Path(directory) / run
    base.mkdir(exist_ok=False)
    index = []

    def add(case, rel, role, note):
        path = base / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.exists():
            raise FileExistsError(rel)
        index.append(dict(id=case, file=rel, role=role, note=note))
        return path

    def ff(out, *args):
        subprocess.run(
            [
                str(FF),
                "-nostdin",
                "-n",
                "-hide_banner",
                "-loglevel",
                "error",
                "-filter_threads",
                "2",
                *map(str, args),
                str(out),
            ],
            check=True,
            timeout=240,
        )

    def movie(out, seconds, size="576x1024", fps=30, codec="avc", audio=1, vfr=False):
        # A brief white patch and a matching tone burst at each second for A/V sync.
        inputs = ["-f", "lavfi", "-i", f"testsrc2=s={size}:r={fps}:d={seconds}"]
        for tone in [660, 1100][:audio]:
            inputs.extend(
                [
                    "-f",
                    "lavfi",
                    "-i",
                    f"aevalsrc=0.08*sin(2*PI*{tone}*t)*lt(mod(t\\,1)\\,0.1):s=48000:d={seconds}",
                ]
            )
        mapping = ["-map", "0:v"]
        for i in range(audio):
            mapping.extend(["-map", f"{i + 1}:a"])
        video = (
            "drawbox=x=10:y=10:w=80:h=60:color=white:t=fill:enable='lt(mod(t,1),0.1)'"
        )
        if vfr:
            video += ",select='not(eq(mod(n,5),2))'"
        enc = {
            "avc": [
                "-c:v",
                "libx264",
                "-crf",
                "28",
                "-preset",
                "veryfast",
                "-threads:v",
                "4",
                "-pix_fmt",
                "yuv420p",
                "-g",
                str(fps * 2),
            ],
            "hevc": [
                "-c:v",
                "libx265",
                "-crf",
                "27",
                "-tag:v",
                "hvc1",
                "-preset",
                "ultrafast",
                "-x265-params",
                "log-level=error:pools=2:frame-threads=2",
                "-pix_fmt",
                "yuv420p10le",
            ],
        }[codec]
        audio_opts = (
            ["-c:a", "aac", "-b:a", "72k", "-ar", "48000", "-threads:a", "1"]
            if audio
            else []
        )
        ff(
            out,
            *inputs,
            *mapping,
            "-vf",
            video,
            "-fps_mode:v",
            "vfr" if vfr else "cfr",
            *enc,
            "-color_primaries",
            "bt709",
            "-colorspace",
            "bt709",
            "-color_trc",
            "bt709",
            "-color_range",
            "tv",
            *audio_opts,
            "-movflags",
            "+faststart+use_metadata_tags",
            "-metadata",
            "title=Fixture Ω",
            "-metadata",
            "creation_time=2026-03-08T06:59:59Z",
        )

    primary = add(
        "V20",
        "inputs/20s.mp4",
        "video",
        "H.264 portrait, 30 fps, AAC, 20 s, sync marks",
    )
    movie(primary, 20)
    movie(
        add(
            "V44",
            "inputs/44s.mp4",
            "video",
            "H.264 portrait, 44 s, variable frame timing, AAC",
        ),
        44,
        vfr=True,
    )
    movie(
        add(
            "V10", "inputs/10bit.mov", "video", "10-bit HEVC 1080 × 1920 SDR, AAC, 2 s"
        ),
        2,
        "1080x1920",
        codec="hevc",
    )
    movie(
        add("V00", "inputs/silent.mov", "video", "No audio, 24 fps"),
        2,
        "640x360",
        24,
        audio=0,
    )
    movie(
        add("V02", "inputs/two-audio.mp4", "video", "Two distinct audio tracks"),
        3,
        "640x360",
        audio=2,
    )
    rotated = add(
        "V90", "inputs/rotated.mov", "video", "90° display matrix, encoded 640 × 360"
    )
    ff(
        rotated,
        "-display_rotation:v:0",
        "90",
        "-i",
        base / "inputs/two-audio.mp4",
        "-map",
        "0:v",
        "-map",
        "0:a:0",
        "-c",
        "copy",
        "-movflags",
        "+faststart",
    )
    ff(
        add(
            "P20",
            "controls/new-tags.mp4",
            "same",
            "V20 stream copy with a different title and container placement",
        ),
        "-i",
        primary,
        "-map",
        "0",
        "-c",
        "copy",
        "-map_metadata",
        "-1",
        "-metadata",
        "title=Edited Ω",
        "-movflags",
        "use_metadata_tags",
    )
    ff(
        add(
            "N20",
            "controls/new-audio.mp4",
            "mismatch",
            "V20 video retained, replaced audio",
        ),
        "-i",
        primary,
        "-f",
        "lavfi",
        "-i",
        "anullsrc=channel_layout=mono:sample_rate=48000:d=20",
        "-map",
        "0:v",
        "-map",
        "1:a",
        "-c:v",
        "copy",
        "-c:a",
        "aac",
    )
    ff(
        add(
            "N02", "controls/dropped-track.mp4", "mismatch", "V02 lost secondary audio"
        ),
        "-i",
        base / "inputs/two-audio.mp4",
        "-map",
        "0:v",
        "-map",
        "0:a:0",
        "-c",
        "copy",
    )
    ff(
        add(
            "N90",
            "controls/rotation-lost.mov",
            "mismatch",
            "V90 same samples with rotation removed",
        ),
        "-display_rotation:v:0",
        "0",
        "-i",
        rotated,
        "-map",
        "0",
        "-c",
        "copy",
    )
    ff(
        add(
            "NTS",
            "controls/duration.mp4",
            "mismatch",
            "V20 changed timestamps, same sample content",
        ),
        "-itsscale",
        "1.125",
        "-i",
        primary,
        "-map",
        "0",
        "-c",
        "copy",
    )
    with primary.open("rb") as original:
        add(
            "CB1", "invalid/truncated.mp4", "reject", "Incomplete video asset"
        ).write_bytes(original.read(208))

    # Encode synthetic test charts, with separate metadata-only control records.
    def chart(out, dims, codec, pixel, pattern="testsrc"):
        ff(
            out,
            "-f",
            "lavfi",
            "-i",
            f"{pattern}=size={dims}:rate=1:duration=1",
            "-frames:v",
            "1",
            "-threads:v",
            "1",
            "-c:v",
            codec,
            "-pix_fmt",
            pixel,
            "-update",
            "1",
        )

    jpeg = add("J00", "inputs/a/IMG_0001.jpg", "photo", "No EXIF, 4:4:4 sampling")
    chart(jpeg, "1536x1024", "mjpeg", "yuvj444p")
    chart(
        add(
            "J02",
            "inputs/b/IMG_0001.jpg",
            "photo",
            "Duplicate filename with different data",
        ),
        "1024x1536",
        "mjpeg",
        "yuvj420p",
        "testsrc2",
    )
    chart(
        add("J48", "inputs/large.jpeg", "photo", "48 MP memory test at 8000 × 6000"),
        "8000x6000",
        "mjpeg",
        "yuvj420p",
    )
    exif = piexif.dump(
        {
            "0th": {271: b"Test Lab", 272: b"Chart 01", 274: 1},
            "Exif": {36867: b"2026:11:01 01:30:00", 34855: 160, 33434: (1, 125)},
            "GPS": {
                1: b"N",
                2: ((0, 1), (0, 1), (0, 1)),
                3: b"E",
                4: ((0, 1), (0, 1), (0, 1)),
            },
        }
    )
    original = jpeg.read_bytes()
    assert original[:2] == b"\xff\xd8"
    tagged = add(
        "J01",
        "inputs/天文 照片 01.jpeg",
        "photo",
        "Synthetic EXIF, 0/0 GPS and local time without zone",
    )
    tagged.write_bytes(
        original[:2]
        + b"\xff\xe1"
        + struct.pack(">H", len(exif) + 2)
        + exif
        + original[2:]
    )
    add("CJ1", "invalid/truncated.jpg", "reject", "Missing JPEG scan data").write_bytes(
        original[:180]
    )
    png = add(
        "S00", "inputs/screen.png", "photo", "1179 × 2556 RGBA chart, screenshot-like"
    )
    chart(png, "1179x2556", "png", "rgba")
    chart(
        add("S16", "inputs/precision.png", "photo", "16-bit per channel RGB"),
        "420x300",
        "png",
        "rgb48be",
    )
    chart(
        add("T01", "inspect/chart.tif", "inspect", "TIFF 16-bit, qualification input"),
        "420x300",
        "tiff",
        "rgb48le",
    )
    body = png.read_bytes()
    assert body[12:16] == b"IHDR"
    chunk = b"eXIf" + exif[6:]
    block = struct.pack(">I", len(chunk) - 4) + chunk + struct.pack(">I", crc32(chunk))
    add(
        "S01", "inputs/with-gps.png", "photo", "Same chart as S00 with synthetic EXIF"
    ).write_bytes(body[:33] + block + body[33:])
    add("CS1", "invalid/crc.png", "reject", "Corrupt PNG chunk checksum").write_bytes(
        body[:32] + bytes([body[32] ^ 1]) + body[33:]
    )
    shutil.copyfile(
        png,
        add(
            "CX1",
            "invalid/wrong-container.mp4",
            "reject",
            "PNG bytes with MP4 extension, no silent video processing",
        ),
    )
    add("CX0", "invalid/empty.mov", "reject", "Zero bytes, no session").touch()
    for row in index:
        path = base / row["file"]
        row.update(bytes=path.stat().st_size, sha256=digest(path))
    manifest = {
        "id": run,
        "scope": "Synthetic QA inputs only. Zero device or editor output.",
        "generator": digest(Path(__file__)),
        "executable": ENGINE_SHA,
        "dependencies": {n: version(n) for n in ["imageio-ffmpeg", "piexif"]},
        "cases": index,
    }
    (base / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf8"
    )
    print(
        f"{run}: generated {len(index)} local fixtures, {sum(x['bytes'] for x in index)} bytes."
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory")
    generate(parser.parse_args().directory)
