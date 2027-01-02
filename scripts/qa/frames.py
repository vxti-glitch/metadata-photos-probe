"""Python 3.12 · frames.py · decode every silent simulator frame and extract review intervals with FFmpeg."""

import argparse
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

import av
import numpy as np


def ffmpeg():
    installed = os.environ.get("QA_FFMPEG") or shutil.which("ffmpeg")
    if installed:
        return installed
    import imageio_ffmpeg

    return imageio_ffmpeg.get_ffmpeg_exe()


def decode(path):
    previous = None
    two_ago = None
    frames = []
    with av.open(str(path), "r", options={"protocol_whitelist": "file"}) as src:
        if (
            len(src.streams) != 1
            or not src.streams.video
            or src.streams.video[0].codec_context.name != "h264"
        ):
            raise ValueError("Expected silent sanitized H.264 UI capture")
        src.streams.video[0].thread_count = 1
        src.streams.video[0].thread_count = 2
        for n, frame in enumerate(src.decode(video=0)):
            if frame.is_corrupt or frame.pts is None:
                raise ValueError("Unreadable UI frame")
            time = int(round(frame.time * 1000))
            if frames and time < frames[-1]["ms"]:
                raise ValueError("Nonmonotonic PTS")
            # Thumbnail luma is a motion heuristic, never a pass/fail verdict.
            sample = (
                frame.reformat(width=90, height=192, format="gray")
                .to_ndarray()
                .astype(np.int16)
            )
            diff = np.abs(sample - previous) if previous is not None else sample * 0
            row = dict(
                index=n,
                ms=time,
                mean=round(float(sample.mean()), 2),
                mad=round(float(diff.mean()), 2),
                coverage=round(float((diff > 14).mean()), 4),
                peak=int(diff.max()),
                dark=round(float((sample < 10).mean()), 4),
                white=round(float((sample > 244).mean()), 4),
            )
            if previous is not None:
                row["gap"] = time - frames[-1]["ms"]
                if (
                    two_ago is not None
                    and row["mad"] > 14
                    and frames[-1]["mad"] > 14
                    and np.abs(sample - two_ago).mean() < 4
                ):
                    frames[-1]["reverted"] = True
            two_ago = previous
            previous = sample
            frames.append(row)
    if len(frames) < 5:
        raise ValueError("Too few decoded frames")
    return frames


def blank_spans(frames):
    """Flag the graphite launch mark -> black surface -> drawn UI signature.

    Review only. SpringBoard on a cold simulator, Photos and Files can also
    present blank surfaces. Do not classify a frame by luminance alone.
    """
    hits = []
    first = None
    for i, row in enumerate(frames):
        if row["dark"] > 0.985 and row["mean"] < 4:
            if first is None:
                first = i
            continue
        if first and 9.5 <= frames[first - 1]["mean"] <= 22 and row["mean"] > 8:
            hits.append(
                dict(
                    first=first,
                    last=i - 1,
                    startMs=frames[first]["ms"],
                    untilMs=row["ms"],
                )
            )
        first = None
    return hits


def selection(frames, step, extra):
    picks = {0: {"start"}, len(frames) - 1: {"end"}}

    def mark(i, label):
        if 0 <= i < len(frames):
            picks.setdefault(i, set()).add(label)

    for span in blank_spans(frames):
        for k in (span["first"] - 1, span["first"], span["last"], span["last"] + 1):
            mark(k, "blank-check")
    last = -step
    last_scene = -1000
    bursts = []
    for i, r in enumerate(frames):
        if r["ms"] - last >= step:
            mark(i, "interval")
            last = r["ms"]
        flash = r.get("reverted") or (
            i > 0 and max(r["dark"], r["white"]) > 0.965 and r["mad"] > 10
        )
        moved = r["mad"] > 8 or r["coverage"] > 0.14
        if flash or (moved and r["ms"] - last_scene > 470):
            last_scene = r["ms"]
            bursts.append([i, r["ms"], "flash-check" if flash else "change"])
            for j in (i - 1, i, i + 1, min(i + 4, len(frames) - 1)):
                mark(j, "flash-check" if flash else "change")
        if r.get("gap", 0) > 380 and r["mad"] > 1:
            mark(i - 1, "before-gap")
            mark(i, "after-gap")
        if any(start <= r["ms"] <= end for start, end in extra):
            mark(i, "detail")
    return [
        {"index": i, "ms": frames[i]["ms"], "reason": sorted(v)}
        for i, v in sorted(picks.items())
    ], bursts


def extract(file, output, step=1600, extra=None):
    if file.suffix != ".mp4" or not re.fullmatch("[a-z0-9-]{2,96}", file.stem):
        raise ValueError("Requires a sanitized QA video")
    frames = decode(file)
    selected, bursts = selection(frames, step, extra or [])
    output.mkdir(parents=True, exist_ok=True)
    names = []
    for row in selected:
        row["file"] = f'{row["ms"]:07d}ms-f{row["index"]:06d}.png'
        names.append(row["file"])
    if not all((output / n).is_file() for n in names):
        # FFmpeg is used for lossless extraction. The selector works on frame
        # numbers, so gaps in simctl presentation times remain visible.
        indices = [r["index"] for r in selected]

        # FFmpeg limits expression recursion, so split a long union into a
        # balanced tree and use one interval for each adjacent run.
        def balanced(parts):
            if len(parts) == 1:
                return parts[0]
            k = len(parts) // 2
            return f"({balanced(parts[:k])}+{balanced(parts[k:])})"

        groups = []
        for n in indices:
            if not groups or groups[-1][1] + 1 != n:
                groups.append([n, n])
            else:
                groups[-1][1] = n
        filt = "select=" + balanced(
            [f"between(n\\,{a}\\,{b})" if b > a else f"eq(n\\,{a})" for a, b in groups]
        )
        selector = output / "selection.filter"
        # File names use the original timestamps. Give the PNG encoder a
        # dense counter to avoid equal DTS when writing sub-frame intervals.
        selector.write_text(filt + ",settb=1/25,setpts=N\n", encoding="ascii")
        command = [
            ffmpeg(),
            "-hide_banner",
            "-loglevel",
            "error",
            "-nostdin",
            "-xerror",
            "-n",
            "-filter_threads",
            "1",
            "-threads:v",
            "1",
            "-protocol_whitelist",
            "file",
            "-threads:v",
            "2",
            "-filter_threads",
            "1",
            "-i",
            str(file),
            "-/filter:v",
            str(selector),
            "-fps_mode",
            "passthrough",
            "-enc_time_base:v",
            "filter",
            "-start_number",
            "0",
            "-threads:v",
            "1",
            str(output / "take-%06d.png"),
        ]
        subprocess.run(command, timeout=300, check=True)
        for idx, n in enumerate(names):
            src = output / f"take-{idx:06d}.png"
            dest = output / n
            if dest.exists():
                if src.read_bytes() != dest.read_bytes():
                    raise ValueError("Changed frame")
                src.unlink()
            else:
                src.rename(dest)
        if list(output.glob("take-*.png")):
            raise ValueError("Extra frames")
    record = {
        "clip": file.name,
        "decoded": len(frames),
        "lastMs": frames[-1]["ms"],
        "stepMs": step,
        "selected": selected,
        "bursts": bursts,
        "blankChecks": blank_spans(frames),
        "gapsOver380": sum(1 for r in frames if r.get("gap", 0) > 380),
        "frames": frames,
    }
    (output / "index.json").write_text(json.dumps(record, separators=(",", ":")) + "\n")
    print(
        file.name,
        len(frames),
        "decoded",
        record["lastMs"],
        "ms",
        len(bursts),
        "regions",
        len(selected),
        "selected",
    )
    return record


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("clip", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--step", type=int, default=1600)
    parser.add_argument("--interval", nargs=2, type=int, action="append")
    args = parser.parse_args()
    extract(args.clip, args.output, args.step, args.interval)
