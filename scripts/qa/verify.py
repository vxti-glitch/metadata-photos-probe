"""Python 3.12 · Runner-only validation of native and Flutter exports."""

import base64
import io
import json
import re
import sys
import tempfile
from datetime import datetime, timezone
from fractions import Fraction
from pathlib import Path
from zipfile import ZipFile

import av
import numpy as np
import video as v

m = v.m
need = m.require
m.IMAGE_TAGS["exposureCompensation"] = "ExposureCompensation"


def audio_first(path):
    tracks = m.media(path, "mp4")["streams"]
    need(
        [s["codec_type"] for s in tracks] == ["audio", "video"], "expected audio first"
    )
    a, b = tracks
    need(
        a["codec_name"] == "aac"
        and int(a["sample_rate"]) == 44100
        and a["channels"] == 2,
        "stereo AAC",
    )
    need(
        b["codec_name"] == "h264"
        and b["width"] == 576
        and b["height"] == 1024
        and b["samples"] == 285,
        "portrait",
    )
    need(
        abs(float(b["duration"]) - 9.5) < 0.001
        and abs(float(a["duration"]) - 9.472) < 0.025,
        "different durations",
    )
    args = {"protocol_whitelist": "file", "enable_drefs": "0"}
    starts = []
    times = []
    with av.open(str(path), options=args) as src:
        for frame in src.decode(video=0):
            t = frame.pts * frame.time_base
            times.append(t)
            y = np.ndarray(
                (frame.height, frame.width),
                dtype=np.uint8,
                buffer=frame.planes[0],
                strides=(frame.planes[0].line_size, 1),
            )
            if y[18:55, 20:75].mean() > 208 and (not starts or t - starts[-1] > 0.5):
                starts.append(t)
    need(
        starts == list(range(10)) and times == [Fraction(i, 30) for i in range(285)],
        "video flash readback",
    )
    wave = []
    total = 0
    with av.open(str(path), options=args) as src:
        for f in src.decode(audio=0):
            need(
                f.pts * f.time_base * 44100 == total and f.sample_rate == 44100,
                "sound timing",
            )
            total += f.samples
            wave.append(f.to_ndarray())
    full = np.concatenate(wave, axis=1)
    need(full.shape[0] == 2 and total >= 417000, "both sound channels required")
    offsets = []
    for channel in full:
        values = []
        for t in starts:
            at = int(44100 * t)
            lower = max(0, at - 1600)
            hits = np.flatnonzero(np.abs(channel[lower : at + 2205]) > 0.02)
            need(len(hits), "missing tone")
            offset = (int(hits[0]) + lower - at) / 44.1
            need(abs(offset) <= 5, "sound outside 5 ms")
            need(
                int(abs(np.fft.rfft(channel[at : at + 4410])).argmax()) * 10 == 660,
                "wrong tone",
            )
            values.append(round(offset, 3))
        offsets.append(values)
    return {
        "videoFrames": len(times),
        "flashes": len(starts),
        "stereoOffsetsMs": offsets,
    }


def planned_stamp(values, image):
    val = values["dateTimeOriginal"]
    if image:
        need(
            values["offsetTime"]
            == values["offsetTimeOriginal"]
            == values["offsetTimeDigitized"],
            "EXIF zones differ",
        )
        dt = datetime.strptime(
            val + values["offsetTimeOriginal"], "%Y:%m:%d %H:%M:%S%z"
        )
    else:
        dt = datetime.fromisoformat(val)
        need(dt.tzinfo is not None, "movie missing timezone")
        for scope in ["movie", "media", "track"]:
            for op in ["CreateDate", "ModifyDate"]:
                need(values[scope + op] == val, "shifted video dates")
    need(values["createDate"] == val == values["modifyDate"], "camera dates disagree")
    return dt.astimezone(timezone.utc).isoformat()


def filename_matches(name, *, sequential):
    stem = r"Lab_00(?:4[1-9]|[5-8][0-9]|90)" if sequential else r"IMG_[0-9]{4}"
    return re.fullmatch(stem + r"\.(JPEG|JPG|HEIC|PNG|MOV|MP4)", name) is not None


def validate_plan(row, *, sequential=False, expected_iso=None):
    patch = row["patch"]
    values = patch["values"]
    need(not patch["removals"], "unexpected field removal for this test")
    need(
        not ({"latitude", "longitude", "imageDirection", "altitude"} & values.keys()),
        "unrequested location",
    )
    need(
        values["make"] == "Apple" and values["model"] == "iPhone 15 Pro Max",
        "camera identification",
    )
    need(
        values["focalLength35mm"] == 24
        and values["fNumber"] == 1.78
        and "6.765mm" in values["lensModel"],
        "wrong main lens",
    )
    iso = values["iso"]
    # Manual input is serialized by Dart as a quotient, generated ISO as an int.
    need(type(iso) in (float, int) and float(iso).is_integer(), "nonintegral ISO")
    if expected_iso is not None:
        need(iso == expected_iso, "file-specific ISO")
    else:
        need(40 <= iso <= 1000, "ISO range")
    need(
        any(
            abs(values["exposureTime"] - 1.0 / s) < 1e-14
            for s in (24, 30, 60, 120, 240, 500, 1000)
        ),
        "shutter range",
    )
    image = row["kind"] in {"png", "jpeg", "heic"}
    if image:
        need(
            values["focalLength"] == 6.765
            and values["meteringMode"] == 5
            and values["flash"] == 16
            and values["exposureCompensation"] == 0
            and values["lensMake"] == "Apple",
            "photo-only values",
        )
    need(
        row["status"] in {"verified", "incomplete"} and row["rejected"] == [],
        "invalid verification outcome",
    )
    need(
        bool(row["limitations"] or row["unavailable"])
        == (row["status"] == "incomplete"),
        "missing limitation reason",
    )
    need(
        filename_matches(row["name"], sequential=sequential),
        "unexpected filename",
    )
    need(
        row["name"].split(".")[-1].lower().replace("jpg", "jpeg") == row["kind"],
        "wrong extension",
    )
    return {
        **{
            k: values[k]
            for k in (
                "make",
                "model",
                "lensModel",
                "iso",
                "exposureTime",
                "focalLength35mm",
                "fNumber",
                "software",
            )
        },
        "instant": planned_stamp(values, image),
    }


def decode(s):
    return base64.b64decode(s, validate=True)


def qualify_stereo_control(readback):
    name = "audio-first"
    rec = json.loads(m.local(readback, name + ".json").read_bytes())
    need(
        rec["name"] == name and rec["status"] == "incomplete",
        "native stereo verification status",
    )
    labels = [c["name"] for c in rec["checks"] if c["status"] == "passed"]
    needed = [
        "movie playback tables",
        "movie media bytes",
        "video track count",
        "requested metadata",
        "video exposed track inventory",
        "video exposed duration",
        "retained embedded metadata",
        "requested movie dates",
        "track 1 compressed data / timing / format",
        "track 2 compressed data / timing / format",
    ]
    need(
        len(labels) == len(rec["checks"]) and all(labels.count(k) == 1 for k in needed),
        "native stereo checks",
    )
    a = m.local(readback, name + "-source.mp4", rec["sourceSHA256"])
    b = m.local(readback, name + "-copy.mp4", rec["copySHA256"])
    patch = rec["expected"]
    need(
        len(patch["values"]) == 23
        and not patch["removals"]
        and m.digest(a) != m.digest(b),
        "native stereo plan",
    )
    need(v.track_tables(a) == v.track_tables(b), "native stereo track tables")
    need(
        not m.differences(m.media(a, "mp4"), m.media(b, "mp4")),
        "native stereo payload or timing",
    )
    tags = m.independent_tags([a, b])
    observed = m.check_movie(a, b, patch["values"], [], tags[a], tags[b], False)
    need(set(observed["fields"]) == set(patch["values"]), "native stereo fields")
    need(
        set(observed["cameraPlacement"]) == {"make", "model"} | m.TRACK,
        "native stereo camera tags",
    )
    sync = audio_first(b)
    need(audio_first(a) == sync, "native stereo sync")
    print(
        "Separate stereo control passed",
        len(observed["fields"]),
        "fields and",
        sync["flashes"],
        "markers",
        flush=True,
    )
    return {
        "sync": sync,
        "observed": observed,
        "digest": m.digest(b),
        "status": rec["status"],
    }


def qualification(folder):
    def supplied(name):
        return m.local(folder, name).read_bytes()

    native = supplied("native-tests.log").decode("utf8")
    for test in (
        "testEditorThroughPlatformChannels",
        "testDisposablePhotosOriginalEditSaveAndReimport",
        "testRoundedRetryUsesOriginalFrozenValuesAndDoesNotWriteTwice",
    ):
        need(re.search(test + r"[^\r\n]*passed", native), "missing test " + test)
    obj = json.loads(supplied("editor-flow.json"))
    count = len(obj["plans"])
    need(obj["editorFlowSchema"] == 1 and count in (11, 12), "bad attachment")
    need(
        re.search(
            "EDITOR_FLOW_OK single=1 mixed="
            + str(count - 1)
            + r" recovery=1 files=2 zip=1",
            native,
        ),
        "missing journey",
    )
    first, *batch = obj["plans"]
    need(first["kind"] == "png" and first["status"] == "verified", "screenshot status")
    validate_plan(first)
    common = validate_plan(batch[0])
    need(
        all(validate_plan(r) == common for r in batch),
        "mixed batch did not share the same edit",
    )
    need(
        len({r["digest"] for r in obj["plans"]})
        == count
        == len({r["source"] for r in obj["plans"]}),
        "reused copy or input",
    )
    names = {r["name"] for r in batch}
    need(len(names) == count - 1, "output name collision")
    readback = folder / "readback"
    sources = {}
    samples = ["png", "jpeg", "heic", "mp4", "mov", *v.EXTENDED.keys()]
    if count == 12:
        samples.append("audio-first")
    for name in samples:
        rec = json.loads(m.local(readback, name + ".json").read_bytes())
        ext = (
            v.EXTENDED[name][0]
            if name in v.EXTENDED
            else "mp4"
            if name == "audio-first"
            else name
        )
        original = m.local(readback, name + "-source." + ext, rec["sourceSHA256"])
        sources[m.digest(original)] = (original, name, ext)
    need(set(sources) == {r["source"] for r in batch}, "different original(s)")
    if count == 12:
        listing = supplied("fixture-checksums.txt").decode("utf8").splitlines()
        need(
            len(listing) == 12 and native.count("EDITOR_FIXTURES_OK 12") >= 2,
            "fixture gate",
        )
        need(
            set(entry.split("  ")[1] for entry in listing)
            == {a.name for a, _, _ in sources.values()} | {"screen-source.png"},
            "source inventory mismatch",
        )
        for entry in listing:
            checksum, filename = entry.split("  ")
            m.local(readback, filename, checksum)
    archive = decode(obj["archive"])
    result = {}
    with tempfile.TemporaryDirectory() as directory:
        temp = Path(directory).resolve()
        tagged = temp / "readback.jpeg"
        jpeg = m.local(readback, "jpeg-source.jpeg")
        tagged.write_bytes(decode(obj["tagRoundTrip"]))
        need(m.digest(jpeg) != m.digest(tagged), "unchanged control")
        need(
            not m.differences(m.media(jpeg, "jpeg"), m.media(tagged, "jpeg")),
            "readback changed image",
        )
        evidence = m.independent_tags([jpeg, tagged])
        expected = dict(
            latitude=-0.25,
            longitude=-1.5,
            altitude=-2.5,
            imageDirection=170,
            exposureCompensation=-0.5,
            exposureTime=1 / 60,
            focalLength35mm=24,
        )
        measured = m.check_picture(
            expected, [], evidence[jpeg], evidence[tagged], False
        )
        need(
            set(expected) == set(measured["fields"])
            and "EDITOR_TAGS_OK transferred=7" in native,
            "readback fields",
        )
        original = temp / "input.png"
        original.write_bytes(decode(obj["screenshot"]))
        need(m.digest(original) == first["source"], "wrong screenshot input")
        if count == 12:
            need(
                original.read_bytes()
                == m.local(readback, "screen-source.png").read_bytes(),
                "unexpected screen fixture",
            )
        single = temp / "output.png"
        single.write_bytes(decode(obj["copy"]))
        pairs = [("screen", first, original, single)]
        with ZipFile(io.BytesIO(archive)) as z:
            need(
                len(z.infolist()) == len(names) and set(z.namelist()) == names,
                "archive members",
            )
            need(
                all(
                    0 < x.file_size < 32 * 1024 * 1024 and not x.is_dir()
                    for x in z.infolist()
                ),
                "unexpected entry",
            )
            need(z.testzip() is None, "archive CRC")
            for i, row in enumerate(batch):
                a, name, ext = sources[row["source"]]
                need(row["kind"] == ext, "declared input format")
                b = temp / (str(i) + "." + ext)
                b.write_bytes(z.read(row["name"]))
                pairs.append((name, row, a, b))
        tags = m.independent_tags(
            sorted({p for name, r, a, b in pairs for p in [a, b]})
        )
        for name, row, a, b in pairs:
            kind = row["kind"]
            need(
                m.digest(b) == row["digest"] != row["source"],
                "ZIP and Files export differ " + name,
            )
            before, after = m.media(a, kind), m.media(b, kind)
            need(not m.differences(before, after), f"media change {name}")
            patch = row["patch"]
            extras = {}
            if kind in ("mov", "mp4"):
                observed = m.check_movie(
                    a, b, patch["values"], patch["removals"], tags[a], tags[b], False
                )
                need(
                    set(observed["cameraPlacement"]) == {"make", "model"} | m.TRACK,
                    "movie camera placement",
                )
                need(v.track_tables(a) == v.track_tables(b), "presentation changed")
                if name in v.EXTENDED:
                    need(
                        v.streams(a, name) == v.streams(b, name), "sample stream change"
                    )
                    extras["sync"] = v.sync(b, name)
                    need(extras["sync"] == v.sync(a, name), "A/V sync change")
                if name == "pq10":
                    need(v.hdr(a) == v.hdr(b), "HDR side data change")
                    extras["PQ10"] = True
                if name == "audio-first":
                    need(audio_first(a) == audio_first(b), "stereo A/V shift")
                    extras["sync"] = audio_first(b)
            else:
                observed = m.check_picture(
                    patch["values"], patch["removals"], tags[a], tags[b], False
                )
                if name == "screen":
                    need(before["size"] == (1125, 2436), "incorrect screenshot fixture")
                    if count == 12:
                        need(
                            before["mode"] == "RGB"
                            and a.read_bytes().count(b"IDAT") == 472
                            and b.read_bytes().count(b"IDAT") == 472,
                            "RGB layout or chunks changed",
                        )
            need(set(observed["fields"]) == set(patch["values"]), "partial check")
            print(
                name,
                row["status"],
                len(observed["fields"]),
                "fields and media matched",
                flush=True,
            )
            result[name] = {"row": row, "verified": observed, "media": before, **extras}
    photo = re.findall(r"EDITOR_PHOTOS ([a-z0-9-]+) reimported", native)
    need(
        set(photo)
        == set(
            ["screen", "jpeg", "heic", "portrait20", "variable44", "audio-first", "mov"]
            if count == 12
            else ["png", "jpeg", "heic", "portrait20", "variable44", "mov"]
        ),
        "PhotoKit coverage",
    )
    need(count == 12 and len(photo) >= 7, "Incomplete simulator sample set")
    return dict(
        outputs=count,
        fields=sum(len(q["verified"]["fields"]) for q in result.values()),
        verified=sum(r["status"] == "verified" for r in obj["plans"]),
        incomplete=sum(r["status"] == "incomplete" for r in obj["plans"]),
        photosReimports=len(set(photo)),
        zipMembers=len(names),
        inspectedCopyFields=len(measured["fields"]),
        distinctSourceAndCopyIDs=True,
        sharedBatchEdits=True,
        packetTiming=True,
        visualAudioMarkers=True,
        pqSideData=True,
    )


def validate(folder, include_flow):
    need(m.EXIF and m.PROBE, "Reader tools unavailable")
    controls = folder / "readback"
    images = m.editor_pairs(controls)
    extended = v.extended(controls)
    stereo = qualify_stereo_control(controls)
    summary = dict(
        cases=len(images) + len(extended) + 1,
        createOrReplace=sum(
            len(q["expected"]["values"]) for q in (*images.values(), *extended.values())
        )
        + len(stereo["observed"]["fields"]),
        removals=sum(len(q["expected"]["removals"]) for q in images.values()),
        maxMarkerOffsetMs=max(s["peakOffsetMs"] for s in extended.values()),
        stereoFlashes=stereo["sync"]["flashes"],
        nativeVerified=sum(
            r["status"] == "verified" for r in (*images.values(), *extended.values())
        ),
        nativeIncomplete=sum(
            r["status"] == "incomplete" for r in (*images.values(), *extended.values())
        )
        + 1,
        pythonAV=av.__version__,
        numpy=np.__version__,
        exiftool=m.run(m.EXIF, "-config", "", "-ver").strip(),
        probe=m.run(m.PROBE, "-version").splitlines()[0].split()[2],
    )
    if include_flow:
        summary["simulator"] = qualification(folder)
    return summary


if __name__ == "__main__":
    print(
        json.dumps(
            validate(Path(sys.argv[1]).resolve(), "--flow" in sys.argv), sort_keys=True
        )
    )
