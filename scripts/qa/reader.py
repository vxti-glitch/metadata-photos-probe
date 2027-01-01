"""Independent comparisons for the lab corpus and synthetic Apple engine outputs.
No production media, file writes to inputs, network reads or account access.
"""

from __future__ import annotations

import io
import json
import math
import os
import re
import shutil
import struct
import subprocess
import zlib
from collections import Counter, defaultdict
from datetime import datetime
from fractions import Fraction
from functools import lru_cache
from hashlib import sha256
from pathlib import Path

import av
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
PROBE = shutil.which("ffprobe")
EXIF = shutil.which("exiftool")
PAIRS = (
    "jpeg",
    "png",
    "heic",
    "mov",
    "mp4",
    "png-removed",
    "mov-removed",
    "mp4-removed",
)
DATA = ("mp4", "mov", "heic")


def require(value, message):
    if not value:
        raise ValueError(message)


def digest(path):
    h = sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(part)
    return h.hexdigest()


def local(parent, name, expected=None):
    path = (parent / name).resolve(strict=True)
    require(
        path.is_relative_to(parent.resolve()) and path.is_file(),
        "unexpected fixture path",
    )
    require(path.stat().st_size <= 128 * 1024 * 1024, "outside fixture budget")
    if expected is not None:
        require(digest(path) == expected.lower(), f"{path.name} input digest mismatch")
    return path


def run(*args):
    p = subprocess.run(
        list(map(str, args)),
        cwd=ROOT,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=75,
        env={**os.environ, "LC_ALL": "C", "LANG": "C", "LC_CTYPE": "C"},
    )
    require(
        p.returncode == 0,
        f"{Path(args[0]).name} {p.stderr.decode('utf8', 'replace')[:500]}",
    )
    return p.stdout.decode("utf-8-sig")


def u32(data, at):
    return int.from_bytes(data[at : at + 4], "big")


def update(h, data):
    h.update(struct.pack(">Q", len(data)))
    h.update(data)


def png(data):
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "bad PNG signature")
    at, ids, essence, exif = 8, [], sha256(), 0
    while at < len(data):
        require(at + 12 <= len(data), "short PNG header")
        size = u32(data, at)
        stop = at + size + 12
        require(stop <= len(data), "short PNG chunk")
        code = data[at + 4 : at + 8]
        require(
            zlib.crc32(data[at + 4 : stop - 4]) == u32(data, stop - 4),
            "PNG checksum mismatch",
        )
        if code == b"eXIf":
            exif += 1
        else:
            ids.append(code)
            essence.update(data[at:stop])
        at = stop
        if code == b"IEND":
            break
    require(
        at == len(data)
        and ids
        and ids[0] == b"IHDR"
        and ids[-1] == b"IEND"
        and b"IDAT" in ids
        and exif <= 1,
        "bad PNG structure",
    )
    return essence.hexdigest()


def jpeg(data, allow_xmp=False):
    require(
        data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9"),
        "invalid JPEG envelope",
    )
    h = sha256()
    # ImageIO in the earlier feasibility probe can relocate intact APP13.
    # Keep a separate ordered digest there. New exports require physical order.
    app13 = sha256()
    at = 2
    while at < len(data):
        require(data[at] == 255, "missing JPEG marker")
        start = at
        while at < len(data) and data[at] == 255:
            at += 1
        require(at + 3 <= len(data), "truncated JPEG header")
        marker = data[at]
        if marker == 0xDA:
            h.update(data[start:])
            if allow_xmp:
                update(h, app13.digest())
            return h.hexdigest()
        count = int.from_bytes(data[at + 1 : at + 3], "big")
        end = at + 1 + count
        require(count >= 2 and end <= len(data), "short JPEG segment")
        body = data[at + 3 : end]
        if marker == 0xED and allow_xmp:
            update(app13, data[start:end])
        elif marker != 0xE1 or not (
            body.startswith(b"Exif\0\0")
            or (allow_xmp and body.startswith(b"http://ns.adobe.com/xap/1.0/\0"))
        ):
            h.update(data[start:end])
        at = end
    raise ValueError("JPEG scan absent")


def picture(path, kind, old):
    data = path.read_bytes()
    if kind == "png":
        h = png(data)
    elif kind == "jpeg":
        h = jpeg(data, old)
    else:
        require(data.startswith((b"II*\0", b"MM\0*")), "invalid TIFF header")
        h = sha256(data).hexdigest()
    with Image.open(io.BytesIO(data)) as image:
        require(image.format == kind.upper(), "incorrect image format")
        image.verify()
    with Image.open(io.BytesIO(data)) as image:
        image.load()
        q = sha256()
        # Decoder output, including alpha. No editing or resampling.
        for band in image.getbands():
            update(q, image.getchannel(band).tobytes())
        return {
            "coding": h,
            "pixels": q.hexdigest(),
            "size": image.size,
            "orientation": image.getexif().get(274, 1),
            "mode": image.mode,
            "icc": sha256(image.info.get("icc_profile") or b"").hexdigest(),
        }


def rat(value, scale):
    if value is None:
        return "-"
    return str(value * Fraction(scale))


def movies(path, kind):
    doc = json.loads(
        run(
            PROBE,
            "-v",
            "error",
            "-show_streams",
            "-show_format",
            "-show_data_hash",
            "sha256",
            "-of",
            "json",
            "-protocol_whitelist",
            "file",
            "-enable_drefs",
            "0",
            path,
        )
    )
    require(
        "mov" in doc.get("format", {}).get("format_name", "").split(","),
        "unexpected container format",
    )
    major = doc["format"].get("tags", {}).get("major_brand", "").strip()
    require(
        (kind == "heic" and major in ("heic", "heix", "mif1"))
        or (kind == "mov" and major == "qt")
        or (
            kind == "mp4"
            and major in ("isom", "iso2", "iso5", "mp41", "mp42", "avc1", "M4V")
        ),
        "container brand disagrees with declared fixture type " + major,
    )
    streams = doc.get("streams") or []
    require(any(s.get("codec_type") == "video" for s in streams), "no picture stream")
    output = {"format": doc["format"]["format_name"], "streams": []}
    require(0 < len(streams) <= 16, "unexpected stream count")
    for stream in streams:
        record = {
            key: value
            for key, value in stream.items()
            if key
            not in (
                "tags",
                "side_data_list",
                "bit_rate",
                "nb_read_packets",
                "nb_read_frames",
            )
        }
        record["side"] = [
            it
            for it in stream.get("side_data_list", [])
            if kind != "heic" or it["side_data_type"] != "EXIF metadata"
        ]
        record["language"] = stream.get("tags", {}).get("language")
        output["streams"].append(record)
    hashes = [(sha256(), sha256(), sha256()) for _ in streams]
    counts = Counter()
    with av.open(
        str(path), "r", options={"enable_drefs": "0", "protocol_whitelist": "file"}
    ) as source:
        require(len(source.streams) == len(streams), "disagreement on stream count")
        for packet in source.demux():
            if not packet.size:
                continue
            index = packet.stream.index
            require(0 <= index < len(hashes) and not packet.is_corrupt, "bad packet")
            raw, clock, side = hashes[index]
            update(raw, bytes(packet))
            counts[index] += 1
            t = [
                rat(n, packet.time_base)
                for n in (packet.pts, packet.dts, packet.duration)
            ]
            t.append(bool(packet.is_keyframe))
            update(clock, json.dumps(t).encode())
            for tag in packet.iter_sidedata():
                if kind == "heic" and tag.data_type == "exif":
                    continue
                update(side, f"{counts[index]}.{tag.data_type}".encode())
                update(side, bytes(tag))
    for i, (raw, clock, side) in enumerate(hashes):
        require(counts[i] > 0, "stream without media")
        output["streams"][i].update(
            samples=counts[i],
            payload=raw.hexdigest(),
            timing=clock.hexdigest(),
            packetSide=side.hexdigest(),
        )
    return output


@lru_cache(maxsize=80)
def media(path, kind, old=False):
    if kind in DATA:
        return movies(path, kind)
    return picture(path, kind, old)


def differences(a, b):
    result = [
        k for k in sorted(set(a) | set(b)) if k != "streams" and a.get(k) != b.get(k)
    ]
    if len(a.get("streams", [])) != len(b.get("streams", [])):
        result.append("track count")
    for i, (before, after) in enumerate(
        zip(a.get("streams", []), b.get("streams", []))
    ):
        for k in sorted(set(before) | set(after)):
            if before.get(k) != after.get(k):
                result.append(f"{i}.{before['codec_type']}.{k}")
    return result


def atoms(block):
    at = 0
    while at < len(block):
        require(at + 8 <= len(block), "short BMFF box")
        count, code = u32(block, at), block[at + 4 : at + 8]
        header = 8
        if count == 1:
            require(at + 16 <= len(block), "short large box")
            header, count = 16, int.from_bytes(block[at + 8 : at + 16], "big")
        if count == 0:
            count = len(block) - at
        require(header <= count <= len(block) - at, "invalid BMFF box size")
        yield code.decode("latin1"), block[at + header : at + count]
        at += count


def qt_metadata(body, target, *, selected_keys=None):
    rows = list(atoms(body[4:] if body[:4] == b"\0" * 4 else body))
    tables = [data for name, data in rows if name == "keys"]
    if not tables:
        return
    require(len(tables) == 1, "ambiguous key table")
    table = tables[0]
    keys = [v.decode() if k == "mdta" else None for k, v in atoms(table[8:])]
    require(len(keys) == u32(table, 4), "invalid key count")
    for label, raw in rows:
        if label != "ilst":
            continue
        for t, item in atoms(raw):
            number = int.from_bytes(t.encode("latin1"), "big")
            require(1 <= number <= len(keys), "item missing key")
            key = keys[number - 1]
            if key and (selected_keys is None or key in selected_keys):
                for code, record in atoms(item):
                    if code == "data":
                        require(
                            len(record) >= 8 and u32(record, 0) == 1,
                            f"expected UTF-8 value {key}",
                        )
                        target[key].append(record[8:].decode("utf-8"))


def container_metadata(path):
    result = defaultdict(list)
    dates, scopes = defaultdict(list), defaultdict(list)
    times = {"mvhd": "movie", "tkhd": "track", "mdhd": "media"}
    mdat = []

    def walk(data, parent):
        for name, body in atoms(data):
            if name in ("moov", "trak", "mdia", "udta"):
                require(len(parent) < 5, "deep BMFF")
                walk(body, parent + (name,))
            elif name == "mdat":
                mdat.append(sha256(body).hexdigest())
            elif name == "meta":
                values = defaultdict(list)
                qt_metadata(body, values)
                for key, items in values.items():
                    result[key].extend(items)
                    scopes[key].append("track" if "trak" in parent else "movie")
            elif name in times:
                require(body[0] in (0, 1), "bad date header")
                size = 8 if body[0] else 4
                for i, action in enumerate(("CreateDate", "ModifyDate")):
                    start = 4 + i * size
                    seconds = int.from_bytes(body[start : start + size], "big")
                    dates[times[name] + action].append(seconds - 2082844800)

    walk(path.read_bytes(), ())
    require(
        mdat and dates["movieCreateDate"] and dates["trackCreateDate"],
        "missing media or time",
    )
    return result, scopes, dates, mdat


QT_PREFIX = "com.apple.quicktime."
QT_KEYS = {
    k: QT_PREFIX + k
    for k in (
        "make",
        "model",
        "software",
        "title",
        "description",
        "author",
        "artist",
        "keywords",
        "copyright",
    )
}
QT_KEYS.update(
    {
        "comments": QT_PREFIX + "comment",
        "dateTimeOriginal": QT_PREFIX + "creationdate",
        "lensModel": QT_PREFIX + "camera.lens_model",
        "focalLength35mm": QT_PREFIX + "camera.focal_length.35mm_equivalent",
        "iso": "org.smpte.rdd18.camera.isosensitivity",
        "exposureTime": "org.smpte.rdd18.camera.shutterspeed_time",
        "fNumber": QT_PREFIX + "camera.lens_irisfnumber",
        "latitude": QT_PREFIX + "location.ISO6709",
        "longitude": QT_PREFIX + "location.ISO6709",
        "altitude": QT_PREFIX + "location.ISO6709",
    }
)
TRACK = {"focalLength35mm", "iso", "exposureTime", "fNumber", "lensModel"}
IMAGE_TAGS = {
    "make": "Make",
    "model": "Model",
    "software": "Software",
    "hostComputer": "HostComputer",
    "description": "ImageDescription",
    "artist": "Artist",
    "lensMake": "LensMake",
    "lensModel": "LensModel",
    "iso": "ISO",
    "fNumber": "FNumber",
    "exposureTime": "ExposureTime",
    "flash": "Flash",
    "meteringMode": "MeteringMode",
    "focalLength": "FocalLength",
    "focalLength35mm": "FocalLengthIn35mmFormat",
    "whiteBalance": "WhiteBalance",
    "rating": "Rating",
    "dateTimeOriginal": "DateTimeOriginal",
    "createDate": "CreateDate",
    "modifyDate": "ModifyDate",
    "offsetTime": "OffsetTime",
    "offsetTimeDigitized": "OffsetTimeDigitized",
    "offsetTimeOriginal": "OffsetTimeOriginal",
    "title": "XPTitle",
    "comments": "XPComment",
    "author": "XPAuthor",
    "latitude": "GPSLatitude",
    "longitude": "GPSLongitude",
    "keywords": "XPKeywords",
    "copyright": "Copyright",
    "altitude": "GPSAltitude",
    "exposureCompensation": "ExposureCompensation",
    "imageDirection": "GPSImgDirection",
}
MOVIE_TAGS = {
    "make": "Make",
    "model": "Model",
    "comments": "Comment",
    "artist": "Artist",
    "author": "Author",
    "description": "Description",
    "latitude": "GPSCoordinates",
    "longitude": "GPSCoordinates",
    "altitude": "GPSCoordinates",
    "keywords": "Keywords",
    "copyright": "Copyright",
    "software": "Software",
}
EXTRA = {
    "Orientation",
    "IPTC",
    "GPSLatitudeRef",
    "GPSLongitudeRef",
    "GPSAltitudeRef",
    "GPSImgDirectionRef",
    "ColorSpace",
    "Rotation",
    "ImageWidth",
    "ImageHeight",
    "Error",
    "Warning",
    "BitsPerSample",
    "Duration",
    "ColorPrimaries",
    "TransferCharacteristics",
    "MatrixCoefficients",
    "LensID",
    "ICC_Profile:ProfileDescription",
}


def independent_tags(paths):
    names = sorted(set(IMAGE_TAGS.values()) | set(MOVIE_TAGS.values()) | EXTRA)
    report = json.loads(
        run(
            EXIF,
            "-config",
            "",
            "-G1:4",
            "-a",
            "-n",
            "-j",
            "-u",
            "-api",
            "LargeFileSupport=1",
            *["-" + key for key in names],
            *paths,
        )
    )
    require(len(report) == len(paths), "partial ExifTool read")
    results = {}
    for row in report:
        path = Path(row.pop("SourceFile")).resolve(strict=True)
        require(path in paths and path not in results, "invalid ExifTool mapping")
        require(
            not any(k.endswith(":Error") for k in row), f"reader rejected {path.name}"
        )
        results[path] = row
    return results


def tags_for(row, name, movie=False):
    groups = (
        ("Keys", "UserData", "ItemList", "QuickTime", "Track")
        if movie
        else ("IFD0", "ExifIFD", "GPS", "XMP-", "IFD1", "InteropIFD")
    )
    return {
        key: value
        for key, value in row.items()
        if key.endswith(":" + name) and key.startswith(groups)
    }


def equal(actual, expected, field=None):
    if isinstance(expected, (float, int)):
        try:
            if (
                isinstance(expected, bool)
                or isinstance(actual, bool)
                or not math.isfinite(expected)
            ):
                return False
            n = float(actual)
            if not math.isfinite(n):
                return False
            if field in {
                "iso",
                "rating",
                "whiteBalance",
                "flash",
                "meteringMode",
                "focalLength35mm",
            }:
                return n == expected
            if field in {"latitude", "longitude"}:
                return abs(n - expected) <= 1e-6
            if field == "exposureTime":
                return n > 0 and abs(n - expected) <= max(1e-12, 1e-6 * abs(expected))
            return abs(n - expected) <= max(1e-6, 1e-6 * abs(expected))
        except (ValueError, TypeError):
            return False
    return str(actual) == expected


def check_camera_placement(path, expected):
    """Check the address of written QuickTime keys independently of the decoded text."""
    fields = ({"make", "model"} | TRACK).intersection(expected)
    if not fields:
        return {}
    names = {QT_KEYS[field]: field for field in fields}
    hits = defaultdict(list)

    def walk(data, parents, track=None):
        for code, body in atoms(data):
            if code in ("moov", "trak", "udta", "mdia"):
                require(len(parents) < 5, "unexpected camera container depth")
                owner = track
                if code == "trak":
                    types = [
                        hdr[8:12]
                        for name, media in atoms(body)
                        if name == "mdia"
                        for sub, hdr in atoms(media)
                        if sub == "hdlr"
                    ]
                    require(
                        len(types) == 1 and len(types[0]) == 4, "missing track type"
                    )
                    owner = types[0]
                walk(body, parents + (code,), owner)
            elif code == "meta":
                full = body[:4] == bytes(4)
                values = defaultdict(list)
                # Device movies may also carry opaque maker notes. The complete
                # fixture reader remains strict, even for an untargeted record.
                qt_metadata(body, values, selected_keys=names)
                for key in names.keys() & values.keys():
                    field = names[key]
                    handlers = [
                        record[8:12]
                        for child, record in atoms(body[4:] if full else body)
                        if child == "hdlr"
                    ]
                    require(
                        handlers == [b"mdta"], "missing or ambiguous camera handler"
                    )
                    if field in ("make", "model"):
                        require(
                            parents == ("moov",) and not full,
                            "camera identity is not in direct unversioned movie metadata",
                        )
                    else:
                        require(
                            parents == ("moov", "trak") and track == b"vide",
                            "camera data is not on the direct video track",
                        )
                    hits[field].extend(
                        ["/".join((*parents, "meta"))] * len(values[key])
                    )

    walk(path.read_bytes(), ())
    require(
        all(len(hits[field]) == 1 for field in fields),
        "missing or duplicate written camera key",
    )
    return {field: hits[field][0] for field in sorted(fields)}


LOCATION_INDEX = {"latitude": 0, "longitude": 1, "altitude": 2}
COORDINATE = re.compile(r"([+-]\d{2}\.\d+)([+-]\d{3}\.\d+)([+-]\d+\.\d+)?/")
DATE_ALIASES = {"createDate": "movieCreateDate", "modifyDate": "movieModifyDate"}


def check_movie(a, b, expected, removed, before, after, old):
    original, _, original_dates, mdat = container_metadata(a)
    raw, scope, dates, new_mdat = container_metadata(b)
    require(mdat == new_mdat, "media chunks changed")
    if "fNumber" in expected:
        require(
            "org.smpte.rdd18.lens.irisfnumber" not in raw,
            "unexpected alternate aperture",
        )
    readings = {}
    for key, value in expected.items():
        if key.endswith(("CreateDate", "ModifyDate")) or key in (
            "createDate",
            "modifyDate",
        ):
            header = DATE_ALIASES.get(key, key)
            dates_found = dates[header]
            require(
                dates_found
                and len(dates_found) == len(original_dates[header])
                and all(
                    t == int(datetime.fromisoformat(value).timestamp())
                    for t in dates_found
                ),
                f"bad {header} timestamps {dates_found}",
            )
            readings[key] = {"header": dates_found}
            continue
        name = QT_KEYS[key]
        values = raw.get(name, [])
        place = "track" if key in TRACK else "movie"
        # This writer mirrors GPS into the movie and the one video track.
        # Verify both equal values and the two distinct scopes.
        spaces = ["movie", "track"] if key in LOCATION_INDEX else [place]
        require(
            sorted(scope.get(name, [])) == spaces
            and len(values) == len(spaces)
            and len(set(values)) == 1,
            f"{key} scope {scope.get(name)}, values {values}",
        )
        text = values[0]
        if key in LOCATION_INDEX:
            match = COORDINATE.fullmatch(text)
            require(
                match and equal(match[1 + LOCATION_INDEX[key]], value, key),
                "incorrect ISO 6709 coordinate",
            )
        elif key == "fNumber":
            require(text.startswith("F") and equal(text[1:], value, key), "bad iris")
        else:
            require(
                equal(text, value, key), f"{key} returned {text} instead of {value}"
            )
        readings[key] = {place: values}
        if key in MOVIE_TAGS:
            corresponding = tags_for(after, MOVIE_TAGS[key], True)
            if key in {"make", "model"}:
                require(
                    any(k.startswith("Keys:") for k in corresponding),
                    f"ExifTool missing {key} keys",
                )
                require(
                    any(k.startswith("UserData:") for k in corresponding),
                    f"ExifTool missing {key} user data",
                )
            if key in LOCATION_INDEX:
                index = LOCATION_INDEX[key]
                require(
                    corresponding
                    and all(
                        len(str(v).split()) >= max(2, index + 1)
                        and equal(str(v).split()[index], value, key)
                        for v in corresponding.values()
                    ),
                    "coordinate alias mismatch",
                )
            else:
                require(
                    all(equal(v, value, key) for v in corresponding.values()),
                    f"contradictory {key} in {corresponding}",
                )
            readings[key]["exiftool"] = corresponding
    for key in removed:
        if key not in QT_KEYS:
            header = DATE_ALIASES.get(key, key)
            prior = original_dates[header]
            require(
                prior
                and all(t != -2082844800 for t in prior)
                and dates[header] == [-2082844800] * len(prior),
                f"{key} not cleared in all headers",
            )
        else:
            name = QT_KEYS[key]
            occurrences = (
                tags_for(after, MOVIE_TAGS[key], True) if key in MOVIE_TAGS else {}
            )
            if key == "altitude" and "latitude" not in removed:
                # Altitude shares ISO 6709 with both horizontal coordinates.
                a0 = [COORDINATE.fullmatch(t) for t in original.get(name, [])]
                b0 = [COORDINATE.fullmatch(t) for t in raw.get(name, [])]
                require(
                    a0
                    and b0
                    and all(t and t[3] for t in a0)
                    and all(
                        t and t[3] is None and t.groups()[:2] == a0[0].groups()[:2]
                        for t in b0
                    )
                    and len(b0) == 2
                    and sorted(scope[name]) == ["movie", "track"]
                    and occurrences
                    and all(len(str(v).split()) == 2 for v in occurrences.values()),
                    "altitude removal modified the location or left a stale elevation",
                )
            else:
                require(
                    original.get(name) and not raw.get(name) and not occurrences,
                    f"{key} removal unverified",
                )
                if key == "fNumber":
                    require(
                        "org.smpte.rdd18.lens.irisfnumber" not in raw,
                        "uncleared alternate iris",
                    )
        readings[key] = "absent after removal"
    if not old:
        allow = {
            QT_KEYS[key] for key in list(expected) + list(removed) if key in QT_KEYS
        }
        if "fNumber" in expected:
            allow.add("org.smpte.rdd18.lens.irisfnumber")
        for name in (set(original) | set(raw)) - allow:
            require(
                original.get(name) == raw.get(name), f"unrequested change to {name}"
            )
        for name in set(original_dates) | set(dates):
            if name not in {
                DATE_ALIASES.get(k, k) for k in set(expected) | set(removed)
            }:
                require(
                    dates[name] == original_dates[name],
                    f"unrequested date change to {name}",
                )
    result = {"fields": readings, "dates": dates, "mediaData": mdat}
    if not old:
        result["cameraPlacement"] = check_camera_placement(b, expected)
    return result


def check_picture(expected, removed, before, after, old):
    observed = {}
    for key, value in expected.items():
        values = tags_for(after, IMAGE_TAGS[key])
        if key in {"latitude", "longitude"}:
            # Raw EXIF has unsigned DMS and a separate direction. Check both.
            refs = tags_for(after, IMAGE_TAGS[key] + "Ref")
            letter = ("NS" if key == "latitude" else "EW")[value < 0]
            require(
                values
                and refs
                and all(r == letter for r in refs.values())
                and all(equal(item, abs(value), key) for item in values.values()),
                "unexpected coordinate or direction",
            )
        elif key in {"altitude", "imageDirection"}:
            references = tags_for(after, IMAGE_TAGS[key] + "Ref")
            reference = str(int(value < 0)) if key == "altitude" else "T"
            require(
                references
                and all(str(v) == reference for v in references.values())
                and values
                and all(equal(v, abs(value), key) for v in values.values()),
                f"incorrect {key} or reference",
            )
        else:
            require(
                values and all(equal(item, value, key) for item in values.values()),
                f"{key} expected {value}, observed {values}",
            )
        observed[key] = values
    for key in removed:
        name = IMAGE_TAGS[key]
        require(
            tags_for(before, name) and not tags_for(after, name),
            f"{key} removal unverified",
        )
        if key in LOCATION_INDEX or key == "imageDirection":
            require(not tags_for(after, name + "Ref"), f"{key} reference remained")
        observed[key] = "absent after removal"
    for name in (
        "Orientation",
        "ColorSpace",
        "BitsPerSample",
        "ImageWidth",
        "ImageHeight",
        "ProfileDescription",
    ):
        a, b = (
            {str(v) for k, v in row.items() if k.endswith(":" + name)}
            for row in (before, after)
        )
        require(a == b, f"{name} changed {a} {b}")
    touched = {IMAGE_TAGS[key] for key in list(expected) + list(removed)}
    untouched = set(IMAGE_TAGS.values()) - touched
    untouched.update({name + "Ref" for name in untouched if name.startswith("GPS")})
    for name in untouched:
        a, b = (tags_for(row, name) for row in (before, after))
        if old:
            require(
                set(map(str, a.values())) <= set(map(str, b.values())), f"lost {name}"
            )
        else:
            require(a == b, f"unrequested change to {name}: {a} -> {b}")
    return {"fields": observed}


def compare(pairs, old):
    inputs = sorted({p for _, a, b, _, _ in pairs for p in (a, b)})
    tags = independent_tags(inputs)
    results = {}
    for name, a, b, kind, record in pairs:
        before, after = media(a, kind, old), media(b, kind, old)
        changes = differences(before, after)
        require(not changes, f"{name} media changed in {changes}")
        expected = record["expected"]["values"]
        removed = record["expected"]["removals"]
        if kind in ("mov", "mp4"):
            result = check_movie(a, b, expected, removed, tags[a], tags[b], old)
            if not old:
                require(
                    any(s["codec_type"] == "audio" for s in after["streams"]),
                    "missing sound",
                )
                if kind == "mov":
                    require(
                        any(
                            abs(s.get("rotation", 0)) == 90
                            for t in after["streams"]
                            for s in t["side"]
                        ),
                        "rotation sample missing",
                    )
        else:
            result = check_picture(expected, removed, tags[a], tags[b], old)
        results[name] = {
            **record,
            "readback": result,
            "media": before,
            "mediaDifferences": changes,
            "sourceTags": tags[a],
            "copyTags": tags[b],
        }
    return results


def editor_pairs(folder):
    pairs = []
    for name in PAIRS:
        record = json.loads(local(folder, name + ".json").read_text("utf-8"))
        require(
            record["name"] == name
            and record["status"] != "mismatch"
            and not any(c["status"] == "failed" for c in record["checks"]),
            f"bad native outcome {name}",
        )
        kind = name.split("-")[0]
        a = local(folder, f"{name}-source.{kind}", record["sourceSHA256"])
        b = local(folder, f"{name}-copy.{kind}", record["copySHA256"])
        require(digest(a) != digest(b), "unmodified result")
        expected = record["expected"]
        if name.endswith("-removed"):
            require(
                not expected["values"] and len(expected["removals"]) == 4,
                "unexpected removal set",
            )
            require(
                digest(a) == digest(folder / f"{kind}-copy.{kind}"),
                "broken removal chain",
            )
        else:
            require(
                len(expected["values"]) >= 16 and not expected["removals"],
                "insufficient field coverage",
            )
        pairs.append((name, a, b, kind, record))
    return compare(pairs, False)
