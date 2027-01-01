# Python 3.12 · fixtures.py · Windows or ephemeral Apple QA worker
"""Deterministic engineering inputs generated offline. Never reads a camera roll."""

import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
from importlib.metadata import version
from pathlib import Path
from zlib import crc32

import piexif
from PIL import ImageCms

ENGINE_SHA = "3256173f3f8bffd7df12227c68adf68025edb1832273a9530688a7bb1ed8edec"
HOSTED = (
    sys.platform == "darwin"
    and os.environ.get("EDITOR_CI_HOST") == "github-hosted"
    and os.environ.get("QA_LANE") == "corpus"
)
if HOSTED:
    FF = Path(shutil.which("ffmpeg") or "missing-ffmpeg").resolve(strict=True)
else:
    import imageio_ffmpeg

    FF = Path(imageio_ffmpeg.get_ffmpeg_exe()).resolve()


def digest(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def generate(directory):
    run = "fixtures"
    if not HOSTED and digest(FF) != ENGINE_SHA:
        raise RuntimeError(
            "Review the local FFmpeg dependency before generating inputs."
        )
    base = Path(directory) / run
    base.mkdir(parents=True, exist_ok=False)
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
        video += (
            ",setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
        )
        enc = {
            "avc": [
                "-c:v",
                "libx264",
                "-x264-params",
                "colorprim=bt709:transfer=bt709:colormatrix=bt709",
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
                "log-level=error:pools=2:frame-threads=2:colorprim=bt709:transfer=bt709:colormatrix=bt709",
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
    # Test the boundary between readable metadata, render-critical segments and unknown APP blocks.
    extra_sources = [
        (
            "S11",
            "inputs/pixel.png",
            "1x1 PNG boundary",
            "color=c=blue:s=2x2:r=1:d=1,format=rgba,crop=1:1",
        ),
        (
            "SAA",
            "inputs/alpha.png",
            "Three independent alpha levels",
            "color=c=red@0.0:s=320x232:r=1:d=1,format=rgba,drawbox=x=70:y=0:w=140:h=232:c=blue@0.5:t=fill:replace=1,drawbox=x=230:y=0:w=90:h=232:c=green:t=fill:replace=1",
        ),
        (
            "S25",
            "inputs/spaces and dots..v2.PNG",
            "1125x2436 RGB screenshot",
            "testsrc=s=1125x2436:r=1:d=1",
        ),
    ]
    for code, path, note, input_spec in extra_sources:
        ff(
            add(code, path, "photo", note),
            "-f",
            "lavfi",
            "-i",
            input_spec,
            "-frames:v",
            "1",
            "-threads:v",
            "1",
            "-c:v",
            "png",
            "-update",
            "1",
        )
    webp = add(
        "W01", "inspect/tile.webp", "inspect", "WebP lossless • unsupported for editing"
    )
    if HOSTED:
        chart(base / "tile.png", "150x120", "png", "rgb24")
        subprocess.run(
            ["cwebp", "-quiet", "-lossless", base / "tile.png", "-o", webp],
            check=True,
            timeout=60,
        )
    else:
        ff(
            webp,
            "-f",
            "lavfi",
            "-i",
            "testsrc=s=150x120:r=1:d=1",
            "-frames:v",
            "1",
            "-c:v",
            "libwebp",
            "-lossless",
            "1",
        )
    thumbnail = add("JTH", "inputs/thumb.jpg", "photo", "EXIF thumbnail source, 96x64")
    chart(thumbnail, "96x64", "mjpeg", "yuvj420p")
    rich = add(
        "JRX",
        "inputs/container.jpg",
        "photo",
        "Thumbnail, ICC, GPS, IFD0 rotation, unknown APP15, IPTC and competing XMP dates with Unicode",
    )
    icc = base / "generated.icc"
    icc.write_bytes(ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
    (base / "description.txt").write_text("Chrome Ω 写真", encoding="utf-8")
    binary = os.getenv("EDITOR_QA_EXIFTOOL") or shutil.which("exiftool")
    if not binary:
        raise FileNotFoundError("Provide EDITOR_QA_EXIFTOOL")
    subprocess.run(
        [
            str(Path(binary).resolve()),
            "-config",
            "",
            "-charset",
            "filename=UTF8",
            "-IFD0:Orientation#=6",
            "-GPSLatitude#=0",
            "-GPSLatitudeRef=N",
            "-GPSLongitude#=0",
            "-GPSLongitudeRef=E",
            "-EXIF:DateTimeOriginal=2024:02:29 01:02:03",
            "-EXIF:OffsetTimeOriginal=-03:30",
            "-XMP-exif:DateTimeOriginal=2025:04:05 04:05:06+05:45",
            "-XMP-dc:Description<=description.txt",
            "-IPTC:Caption-Abstract=Test chart",
            "-EXIF:ISO=500",
            "-EXIF:ExposureTime=1/125",
            "-IFD1:ThumbnailImage<=inputs/thumb.jpg",
            "-ICC_Profile<=generated.icc",
            "-o",
            "tagged.jpg",
            "inputs/a/IMG_0001.jpg",
        ],
        check=True,
        cwd=base,
        timeout=45,
        env={**os.environ, "LC_ALL": "C"},
    )
    rich_body = (base / "tagged.jpg").read_bytes()
    opaque = b"QA_APP15\x00" + bytes(range(32))
    rich.write_bytes(
        rich_body[:2]
        + b"\xff\xef"
        + struct.pack(">H", len(opaque) + 2)
        + opaque
        + rich_body[2:]
    )
    bad_exif = b"Exif\0\0MM\0*\xff\xff\xff\xfe"
    add(
        "DX1",
        "invalid/offset.jpg",
        "inspect",
        "JPEG readable but IFD offset outside APP1",
    ).write_bytes(
        original[:2]
        + b"\xff\xe1"
        + struct.pack(">H", len(bad_exif) + 2)
        + bad_exif
        + original[2:]
    )
    add(
        "CX2",
        "invalid/header.heic",
        "reject",
        "Unrecognized signature with bogus atom length",
    ).write_bytes(b"\x00\x01\xff\xffjunk\x00" * 8)
    movie(
        add("V4K", "inputs/quad.mp4", "video", "3840x2160 H.264 12 frames, no audio"),
        1,
        "3840x2160",
        12,
        audio=0,
    )
    ff(
        add(
            "VFRG",
            "inputs/fragmented.mp4",
            "video",
            "Fragmented MP4, empty moov and multiple moof segments",
        ),
        "-i",
        primary,
        "-map",
        "0",
        "-c",
        "copy",
        "-movflags",
        "+frag_keyframe+empty_moov+default_base_moof",
    )
    for row in index:
        path = base / row["file"]
        row.update(bytes=path.stat().st_size, sha256=digest(path))
    manifest = {
        "id": run,
        "scope": "Synthetic QA inputs only. Zero device or editor output.",
        "generator": digest(Path(__file__)),
        "executable": digest(FF),
        "dependencies": {
            n: version(n)
            for n in ["imageio-ffmpeg", "piexif", "pillow"]
            if not (HOSTED and n == "imageio-ffmpeg")
        },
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
