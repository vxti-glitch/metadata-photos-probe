"""Python 3.12 · visual.py · Public interface only, fresh GitHub simulator, no private inputs."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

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
        "documents",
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
    video = clips / (lane + ".mp4")
    original = json.loads(
        execute(
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-count_frames",
            "-show_entries",
            "stream=nb_read_frames,time_base",
            "-of",
            "json",
            incoming,
        )
    )["streams"][0]
    # A long pause can give simctl a very low average FPS. Keep the input
    # clock so a fast navigation burst is not quantized to that average.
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
        "-an",
        "-sn",
        "-dn",
        "-vf",
        "scale=540:-2:flags=lanczos",
        "-fps_mode",
        "passthrough",
        "-enc_time_base:v",
        "demux",
        "-c:v",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        "-crf",
        "18",
        "-preset",
        "veryfast",
        "-movflags",
        "+faststart",
        "-n",
        video,
    )
    streams = json.loads(
        execute(
            "ffprobe",
            "-v",
            "error",
            "-count_frames",
            "-show_entries",
            "stream=codec_name,codec_type,nb_read_frames,width,height,duration",
            "-of",
            "json",
            video,
        )
    )["streams"]
    if (
        len(streams) != 1
        or streams[0]["codec_name"] != "h264"
        or int(streams[0]["nb_read_frames"]) < 5
        or streams[0]["nb_read_frames"] != original["nb_read_frames"]
    ):
        raise ValueError("Capture incomplete")
    item = dict(
        streams[0],
        screens=[],
        capturedFrames=int(original["nb_read_frames"]),
        sourceTimeBase=original["time_base"],
    )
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
    result = PRIVATE / "visual.json"
    summary = json.loads(result.read_bytes()) if result.is_file() else {}
    summary[lane] = item
    result.write_text(json.dumps(summary))
    if lane != "library" and not item["screens"]:
        raise ValueError("No named UI evidence")


if __name__ == "__main__":
    main(sys.argv[1])
