"""Python 3.12 · visual.py · Public interface only, fresh GitHub simulator, no private inputs."""

import json
import math
import os
import re
import subprocess
import sys
from pathlib import Path

from capture_clock import SCALE, clock, verify_clock

PRIVATE = Path(os.environ["QA_PRIVATE"])
PUBLIC = PRIVATE.parent / "qa-public"


def execute(*args):
    return subprocess.check_output(args, timeout=420)


def main(lane):
    if os.environ.get("EDITOR_CI_HOST") != "github-hosted" or lane not in {
        "startup",
        "layout",
        "admission",
        "library",
        "denied",
        "limited",
        "maps",
        "inspector",
        "movie",
        "gallery",
        "documents",
        "recipes",
        "reconnect",
        "inplace",
        "duplicate",
        "direct",
        "external",
        "photos",
        "renewal",
        "checkpoint",
        "restart",
        "workflows",
        "profile",
    }:
        raise ValueError("Only reviewed UI capture scenarios are allowed")
    incoming = PRIVATE / (lane + ".mov")
    pictures = PRIVATE / ("shots-" + lane)
    clips = PUBLIC / "clips"
    shots = PUBLIC / "screens"
    for folder in clips, shots:
        folder.mkdir(parents=True, exist_ok=True)
    # Enrollment uses only masked dummy input and a local ephemeral test service.
    # Picker scenarios have no signed-in user, private media, location or supplied credentials.
    item = {"screens": []}
    errors = []
    try:
        export_screens(lane, pictures, shots, item)
    except (OSError, ValueError, subprocess.SubprocessError, KeyError) as problem:
        errors.append("screens")
        print("QA_FAIL shots-" + lane, type(problem).__name__)
    try:
        export_movie(lane, clips, incoming, item)
    except (
        OSError,
        ValueError,
        subprocess.SubprocessError,
        KeyError,
        IndexError,
    ) as problem:
        errors.append("movie")
        item["captureError"] = type(problem).__name__
        if isinstance(problem, subprocess.CalledProcessError):
            item["captureReturnCode"] = problem.returncode
        if incoming.is_file():
            item["captureBytes"] = incoming.stat().st_size
        print("QA_FAIL movie-" + lane, type(problem).__name__)
    if lane != "library" and not item["screens"]:
        errors.append("missing")
    result = PRIVATE / "visual.json"
    summary = json.loads(result.read_bytes()) if result.is_file() else {}
    item["errors"] = errors
    summary[lane] = item
    result.write_text(json.dumps(summary))
    if errors:
        raise ValueError("Incomplete UI capture for " + lane)


def export_screens(lane, pictures, shots, item):
    if lane in {"checkpoint", "restart", "workflows", "profile"}:
        manifest = [
            {
                "attachments": [
                    dict(suggestedHumanReadableName=p.name, exportedFileName=p.name)
                    for p in sorted(pictures.glob("qa-*.png"))
                ]
            }
        ]
    else:
        execute(
            "xcrun",
            "xcresulttool",
            "export",
            "attachments",
            "--path",
            PRIVATE / (lane + ".xcresult"),
            "--output-path",
            pictures,
        )
        manifest = json.loads((pictures / "manifest.json").read_bytes())
    for case in manifest:
        for row in case["attachments"]:
            tag = row.get("suggestedHumanReadableName", "")
            found = re.match(r"qa-([a-z-]+?)(?:_\d+.*|\.\w+|$)", tag)
            if tag.startswith("Fresh activation after relaunch"):
                label = "fresh"
            elif found:
                label = found[1]
            else:
                continue
            source = pictures / row["exportedFileName"]
            if source.parent != pictures or not source.is_file():
                raise ValueError("Invalid attachment")
            name = lane + "-" + label
            if name in item["screens"]:
                continue
            execute(
                "ffmpeg",
                "-nostdin",
                "-loglevel",
                "error",
                "-xerror",
                "-i",
                source,
                "-map_metadata",
                "-1",
                "-frames:v",
                "1",
                "-n",
                shots / (name + ".png"),
            )
            item["screens"].append(name)


def timestamps(path):
    data = json.loads(
        execute(
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "frame=pts_time,best_effort_timestamp_time:stream=codec_name,time_base,duration,height,width",
            "-of",
            "json",
            path,
        )
    )
    stream = data["streams"][0]
    timeline = [
        float(
            frame["pts_time"]
            if "pts_time" in frame
            else frame["best_effort_timestamp_time"]
        )
        for frame in data["frames"]
    ]
    if len(timeline) < 5 or not all(math.isfinite(t) for t in timeline):
        raise ValueError("Capture incomplete")
    return stream, timeline


def export_movie(lane, clips, incoming, item):
    from fractions import Fraction

    import av

    original, source = timestamps(incoming)
    item.update(capturedFrames=len(source), sourceTimeBase=original["time_base"])
    # A filter graph reinitialization (e.g. when the Simulator rotates) can
    # reset STARTPTS. Restore the independent, absolute camera clock to each
    # encoded packet. No input metadata, EXIF, audio or other streams survive.
    item["sourceReversals"] = sum(b < a for a, b in zip(source, source[1:]))
    item["sourceTies"] = sum(b == a for a, b in zip(source, source[1:]))
    item["sourceSpanUs"] = round((source[-1] - source[0]) * 1000000)
    video = PRIVATE / (lane + "-verified.mp4")
    raw = PRIVATE / (lane + "-pictures.h264")
    execute(
        "ffmpeg",
        "-nostdin",
        "-loglevel",
        "error",
        "-xerror",
        "-i",
        incoming,
        "-map",
        "0:v:0",
        "-map_metadata",
        "-1",
        "-map_chapters",
        "-1",
        "-an",
        "-sn",
        "-dn",
        "-vf",
        "scale=540:-2:flags=lanczos,settb=1/30,setpts=N",
        "-fps_mode",
        "passthrough",
        "-enc_time_base:v",
        "filter",
        "-c:v",
        "libx264",
        "-bf",
        "0",
        "-pix_fmt",
        "yuv420p",
        "-crf",
        "18",
        "-preset",
        "veryfast",
        "-f",
        "h264",
        "-n",
        raw,
    )
    base = Fraction(1, SCALE)
    ticks, corrections = clock(source)
    item["clockCorrections"] = corrections
    item["maxCorrectionMicroseconds"] = round(
        max((b - a for _, a, b in corrections), default=0) * 1e6 / SCALE
    )
    n = 0
    with av.open(
        str(raw), mode="r", format="h264", options={"protocol_whitelist": "file"}
    ) as pictures:
        with av.open(
            str(video),
            mode="w",
            format="mp4",
            options={"video_track_timescale": "60000", "movflags": "+faststart"},
        ) as movie:
            track = movie.add_stream_from_template(pictures.streams.video[0])
            track.time_base = base
            for packet in pictures.demux(video=0):
                if not packet.size:
                    continue
                if n >= len(source):
                    raise ValueError("Extra encoded frame")
                pts = ticks[n]
                packet.pts = pts
                packet.dts = pts
                packet.duration = ticks[n + 1] - pts if n + 1 < len(source) else 1000
                packet.time_base = base
                packet.stream = track
                movie.mux(packet)
                n += 1
    item["packets"] = n
    if n != len(source):
        raise ValueError("Dropped encoded frames")
    output, times = timestamps(video)
    item.update(output)
    item["nb_read_frames"] = str(len(times))
    if (
        len(times) != len(source)
        or output["codec_name"] != "h264"
        or any(a >= b for a, b in zip(times, times[1:]))
    ):
        raise ValueError("Incorrect recording")
    raw_drift = max(
        abs((t - source[0]) - (u - times[0])) for t, u in zip(source, times)
    )
    item["maxRawDriftMicroseconds"] = round(raw_drift * 1e6)
    item["maxDriftMicroseconds"] = round(
        1e6 * max(abs(t / SCALE - (u - times[0])) for t, u in zip(ticks, times))
    )
    final = clips / (lane + ".mp4")
    if final.exists():
        raise ValueError("Duplicate recording")
    video.rename(final)
    verify_clock(item)
    if corrections:
        print("QA_LIMIT adjusted-source-clock-" + lane)


if __name__ == "__main__":
    main(sys.argv[1])
