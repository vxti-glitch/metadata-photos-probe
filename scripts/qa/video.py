"""Python 3.12 · movie_qualification.py · synthetic local editor controls only."""

import json
from fractions import Fraction
from hashlib import sha256

import av
import numpy as np
import reader as m

check = m.require
EXTENDED = {
    "portrait20": ("mp4", "avc1", 576, 1024, 20, 600, 1),
    "variable44": ("mp4", "avc1", 576, 1024, 44, 1056, 1),
    "two-tracks": ("mp4", "avc1", 640, 360, 3, 90, 2),
    "pq10": ("mov", "hvc1", 640, 360, 2, 60, 1),
    "prores": ("mov", "apcn", 640, 360, 2, 60, 1),
}


def streams(path, case):
    ext, codec, width, height, seconds, count, audio = EXTENDED[case]
    info = m.media(path, ext)
    tracks = info["streams"]
    v = tracks[0]
    check(
        len(tracks) == 1 + audio
        and v["codec_type"] == "video"
        and (v["codec_tag_string"], v["width"], v["height"], v["samples"])
        == (codec, width, height, count),
        f"{case} layout",
    )
    check(
        all(
            t["codec_name"] == "aac"
            and t["channels"] == 1
            and int(t["sample_rate"]) == 48000
            for t in tracks[1:]
        ),
        "audio format",
    )
    check(all(abs(float(t["duration"]) - seconds) <= 0.022 for t in tracks), "duration")
    check(len({t["payload"] for t in tracks}) == audio + 1, "duplicated streams")
    color = (
        v.get("pix_fmt"),
        v.get("color_primaries"),
        v.get("color_transfer"),
        v.get("color_space"),
        v.get("color_range"),
    )
    expected = (
        ("yuv420p10le", "bt2020", "smpte2084", "bt2020nc", "tv")
        if case == "pq10"
        else (
            "yuv422p10le" if case == "prores" else "yuv420p",
            "bt709",
            "bt709",
            "bt709",
            "tv",
        )
    )
    check(color == expected, f"{case} color {color}")
    return info


def hdr(path):
    frames = json.loads(
        m.run(
            m.PROBE,
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_frames",
            "-show_entries",
            "frame=pts:frame_side_data",
            "-of",
            "json",
            "-protocol_whitelist",
            "file",
            "-enable_drefs",
            "0",
            path,
        )
    )["frames"]
    check(len(frames) == 60, "HDR frame count")
    parts = {}
    for frame in frames:
        items = [
            a
            for a in frame.get("side_data_list", [])
            if a["side_data_type"]
            in {"Mastering display metadata", "Content light level metadata"}
        ]
        if items:
            parts[str(frame["pts"])] = items
    first = {item["side_data_type"]: item for item in parts["0"]}
    check(
        Fraction(first["Mastering display metadata"]["max_luminance"]) == 1000
        and first["Content light level metadata"]["max_content"] == 1000,
        "synthetic HDR metadata",
    )
    return parts


def sync(path, case):
    """Check actual decoded frames and audible tone starts, using presentation timestamps."""
    _, _, _, _, seconds, count, audio = EXTENDED[case]
    frames, marks, track_info = [], [], []
    args = {"protocol_whitelist": "file", "enable_drefs": "0"}
    with av.open(str(path), options=args) as src:
        for frame in src.decode(video=0):
            t = frame.pts * frame.time_base
            frames.append(t)
            plane = frame.planes[0]
            kind = np.uint8 if frame.format.name == "yuv420p" else np.uint16
            y = np.ndarray(
                (frame.height, frame.width),
                dtype=kind,
                buffer=plane,
                strides=(plane.line_size, np.dtype(kind).itemsize),
            )
            # A small white patch changes for the first three 30 fps ticks.
            # The HDR control uses nominal PQ 723 instead of SDR white.
            on = y[18:55, 20:75].mean() > (
                680 if case == "pq10" else 850 if kind == np.uint16 else 208
            )
            if on and (not marks or float(t - marks[-1]) > 0.5):
                marks.append(t)
    check(
        len(frames) == count and marks == list(range(seconds)),
        f"{case} visual markers {marks}",
    )
    intervals = set(b - a for a, b in zip(frames, frames[1:]))
    expected = (
        {Fraction(1, 30), Fraction(2, 30)}
        if case == "variable44"
        else {Fraction(1, 30)}
    )
    check(intervals == expected, f"{case} unexpected frame spacing {intervals}")
    for i in range(audio):
        offsets = []
        wave = np.zeros(seconds * 48000, dtype=np.float32)
        filled = 0
        with av.open(str(path), options=args) as src:
            for f in src.decode(audio=i):
                at = int(f.pts * f.time_base * 48000)
                check(
                    f.sample_rate == 48000 and at == filled,
                    f"{case} audio timeline {i}",
                )
                end = min(len(wave), at + f.samples)
                if end > at:
                    wave[at:end] = f.to_ndarray()[0, : end - at]
                filled += f.samples
        check(filled >= len(wave), f"{case} incomplete sound")
        tone = (660, 1100)[i]
        for t in marks:
            at = int(t * 48000)
            lower = max(0, at - 1600)
            hits = np.flatnonzero(np.abs(wave[lower : at + 2400]) > 0.025)
            check(len(hits), f"{case} no marker {t} on audio {i}")
            offsets.append(round((lower + int(hits[0]) - at) / 48, 3))
            fft = abs(np.fft.rfft(wave[at : at + 4800]))
            check(int(fft.argmax()) * 10 == tone, f"{case} wrong tone {t} on audio {i}")
            check(
                np.mean(np.abs(wave[at + 9000 : at + 41000])) < 0.001,
                f"{case} silence window {t}",
            )
        check(
            max(map(abs, offsets)) <= 5, f"{case} synthetic marker alignment {offsets}"
        )
        track_info.append({"toneHz": tone, "onsetMinusVideoMs": offsets})
    return {
        "decodedVideoFrames": len(frames),
        "spacingSeconds": sorted(map(str, intervals)),
        "flashes": len(marks),
        "audio": track_info,
    }


def track_tables(path):
    movies = [v for name, v in m.atoms(path.read_bytes()) if name == "moov"]
    check(len(movies) == 1, "need one movie")
    hashes = {}

    def visit(where, body):
        for number, (tag, data) in enumerate(m.atoms(body)):
            if tag in ("trak", "mdia"):
                # Preserve track order without counting inserted metadata boxes.
                prefix = where + "/" + tag + "/"
                instance = len(
                    {
                        k[len(prefix) :].split("/")[0]
                        for k in hashes
                        if k.startswith(prefix)
                    }
                )
                visit(prefix + str(instance), data)
            elif tag in ("meta", "udta"):
                continue
            else:
                if tag in ("mvhd", "mdhd", "tkhd"):
                    check(data[0] in (0, 1), "bad movie version")
                    data = data[:4] + data[20 if data[0] else 12 :]
                key = f"{where}/{tag}"
                check(key not in hashes, f"duplicate {tag}")
                hashes[key] = sha256(data).hexdigest()

    visit("moov", movies[0])
    check(any(key.endswith("/minf") for key in hashes), "missing presentation data")
    return hashes


def extended(folder):
    inputs = {}
    for case, (ext, _, _, _, _, _, audio) in EXTENDED.items():
        record = json.loads(m.local(folder, case + ".json").read_text("utf8"))
        check(
            record["name"] == case and record["status"] == "incomplete",
            f"{case} integrity",
        )
        passed = [c["name"] for c in record["checks"] if c["status"] == "passed"]
        required = [
            "movie playback tables",
            "movie media bytes",
            "video track count",
            "requested metadata",
            "video exposed track inventory",
            "video exposed duration",
            "retained embedded metadata",
        ]
        required.append("requested movie dates")
        required += [
            f"track {i+1} compressed data / timing / format" for i in range(audio + 1)
        ]
        check(
            all(passed.count(label) == 1 for label in required)
            and len(passed) == len(record["checks"]),
            f"{case} media proof incomplete or conflicting",
        )
        a = m.local(folder, case + "-source." + ext, record["sourceSHA256"])
        b = m.local(folder, case + "-copy." + ext, record["copySHA256"])
        expected = record["expected"]
        check(
            len(expected["values"]) == 23
            and not expected["removals"]
            and m.digest(a) != m.digest(b),
            "unexpected patch or unchanged copy",
        )
        inputs[case] = a, b, record
    tags = m.independent_tags(sorted(p for a, b, _ in inputs.values() for p in (a, b)))
    results = {}
    for case, (a, b, record) in inputs.items():
        before, after = streams(a, case), streams(b, case)
        changes = m.differences(before, after)
        check(not changes, f"{case} changed {changes}")
        tables = track_tables(a)
        check(tables == track_tables(b), f"{case} playback tables")
        found = m.check_movie(
            a, b, record["expected"]["values"], [], tags[a], tags[b], False
        )
        check(len(found["fields"]) == 23, "incomplete field readback")
        hdr_info = {}
        if case == "pq10":
            hdr_info = hdr(a)
            check(hdr_info == hdr(b), "HDR frame metadata")
        source_sync, copy_sync = sync(a, case), sync(b, case)
        check(source_sync == copy_sync, f"{case} A/V markers changed")
        peak = max(
            abs(v) for entry in source_sync["audio"] for v in entry["onsetMinusVideoMs"]
        )
        results[case] = {
            **record,
            "presentationSHA256": tables,
            "media": before,
            "mediaDifferences": changes,
            "readback": found,
            "hdr": hdr_info,
            "sync": copy_sync,
            "peakOffsetMs": peak,
        }
    return results
