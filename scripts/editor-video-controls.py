#!/usr/bin/env python3
"""Generate only synthetic test charts in build/. No input media, credentials or app linkage."""
from hashlib import sha256
from pathlib import Path
import json
import os
import platform
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "build" / "editor-video-controls"
# Test tool only. PyPI imageio-ffmpeg 0.8.2 macOS arm64, FFmpeg 9.0.
# https://pypi.org/project/imageio-ffmpeg/0.8.2/#files
WHEEL = ("https://files.pythonhosted.org/packages/dc/4d/6dd3d55215c69761ffcdd5042ac761cc8b70f2777f363e0e7850336523d0/"
         "imageio_ffmpeg-0.8.2-py3-none-macosx_12_0_arm64.whl")
WHEEL_HASH = "113f7c0b6ea4bbc67005ddb0d8b63ed27a35b01c13c79ea9c459442f627aa4f3"
EXEC_HASH = "591260c945d0eef150e3bf82b0ef988bd36a9cecc18ff05d6679617159f0a95e"
BINARY = "imageio_ffmpeg/binaries/ffmpeg-macos-aarch64-v9.0"
CASES = {"portrait20.mp4": (20, 1), "variable44.mp4": (44, 1), "two-tracks.mp4": (3, 2),
         "pq10.mov": (2, 1), "prores.mov": (2, 1), "audio-first.mp4": (9.5, 1)}


def checked(data, expected):
    if sha256(data).hexdigest() != expected:
        raise ValueError("Unexpected test dependency digest")
    return data


def fetch(root):
    wheel = root / "encoder.whl"
    subprocess.run(["/usr/bin/curl", "-q", "--fail", "--silent", "--show-error", "--proto", "=https",
                    "--retry", "2", "--max-time", "90", "--max-filesize", "22625837", "-o", str(wheel), WHEEL],
                   timeout=300, check=True)
    checked(wheel.read_bytes(), WHEEL_HASH)
    target = root / "ffmpeg"
    with zipfile.ZipFile(wheel) as package:
        body = checked(package.read(BINARY), EXEC_HASH)
    with target.open("xb") as stream:
        stream.write(body)
    target.chmod(0o700)
    return target


def generate(ff, folder):
    folder.mkdir(parents=True, exist_ok=False)
    hashes = {}
    for name, (seconds, audio) in CASES.items():
        hdr = name == "pq10.mov"
        prores = name == "prores.mov"
        variable = name == "variable44.mp4"
        audio_first = name == "audio-first.mp4"
        size = "576x1024" if seconds >= 20 or audio_first else "640x360"
        video = f"testsrc2=s={size}:r=30:d={seconds}"
        if hdr:
            # Synthetic 10-bit limited-range neutral PQ steps.
            # No capture or Dolby Vision claim.
            video = (f"nullsrc=s={size}:r=30:d={seconds},format=yuv420p10le,"
                     "geq=lum='64+109*floor(7*X/W)':cb=512:cr=512")
        args = [str(ff), "-nostdin", "-n", "-hide_banner", "-loglevel", "error",
                "-filter_threads", "2", "-f", "lavfi", "-i", video]
        rate = 44100 if audio_first else 48000
        for tone in [660, 1100][:audio]:
            args.extend(["-f", "lavfi", "-i",
                         f"aevalsrc=0.08*sin(2*PI*{tone}*t)*lt(mod(t\\,1)\\,0.1):s={rate}:d={9.472 if audio_first else seconds}"])
        if audio_first:
            args.extend(["-map", "1:a", "-map", "0:v", "-ac:a", "2"])
        else:
            args.extend(["-map", "0:v"])
            for i in range(audio):
                args.extend(["-map", f"{i + 1}:a"])
        if hdr:
            # The marker is level 723, below the mastering peak.
            args.extend(["-vf", "geq=lum='if(lt(X,90)*lt(Y,70)*lt(mod(T,1),0.1),723,lum(X,Y))':cb=512:cr=512",
                         "-c:v", "libx265", "-profile:v", "main10", "-pix_fmt", "yuv420p10le",
                         "-preset", "ultrafast", "-tag:v", "hvc1", "-crf", "15", "-x265-params",
                         "log-level=error:pools=2:frame-threads=1:colorprim=9:transfer=16:colormatrix=9:"
                         "master-display=G(8500,39850)B(6550,2300)R(35400,14600)WP(15635,16450)L(10000000,1):"
                         "max-cll=1000,400:repeat-headers=0",
                         "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc"])
        else:
            vf = "drawbox=x=10:y=10:w=80:h=60:color=white:t=fill:enable='lt(mod(t,1),0.1)'"
            if variable:
                vf += ",select='not(eq(mod(n,5),2))'"
            vf += ",setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
            args.extend(["-vf", vf, "-fps_mode:v", "vfr" if variable else "cfr",
                         "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"])
            if prores:
                args.extend(["-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le",
                             "-bsf:v", "prores_metadata=color_primaries=bt709:color_trc=bt709:colorspace=bt709"])
            else:
                args.extend(["-c:v", "libx264", "-crf", "29", "-pix_fmt", "yuv420p", "-preset", "veryfast",
                             "-x264-params", "colorprim=bt709:transfer=bt709:colormatrix=bt709"])
        path = folder / name
        args.extend(["-color_range", "tv", "-threads:v", "2", "-c:a", "aac", "-ar", str(rate),
                     "-b:a", "72k", "-threads:a", "1", "-movflags", "+faststart",
                     "-metadata", "creation_time=2026-03-08T06:59:59Z", str(path)])
        subprocess.run(args, check=True, timeout=180, cwd=folder,
                       env={k: v for k, v in os.environ.items() if k in ("PATH", "TMPDIR", "WINDIR", "SystemRoot")})
        if path.is_symlink() or not 1024 < path.stat().st_size < 32 * 1024 * 1024:
            raise RuntimeError("Unexpected synthetic clip size")
        hashes[name] = sha256(path.read_bytes()).hexdigest()
        print(name, path.stat().st_size, hashes[name], flush=True)
    with (folder / "fixtures.json").open("x", encoding="utf-8") as output:
        json.dump(hashes, output, sort_keys=True)


if __name__ == "__main__":
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("Video controls require the pinned macOS ARM64 test tool")
    if BASE.resolve() != BASE or BASE.exists():
        raise SystemExit("Use a fresh private build directory")
    with tempfile.TemporaryDirectory(prefix="editor-qa-") as tmp:
        generate(fetch(Path(tmp)), BASE)
