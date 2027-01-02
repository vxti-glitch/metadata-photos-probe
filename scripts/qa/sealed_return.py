"""Python 3.12 · sealed_return.py · optional owner-only return of a verified QA package."""

import hashlib
import os
import re
import subprocess
import tarfile
from pathlib import Path
from tempfile import TemporaryDirectory

TOOL = "age-v1.4.0-darwin-arm64.tar.gz"
DIGEST = "4df1e454ac5385da12332df159e74c1c834cd59aac80dc084d0dcac3a9ce4876"
REPOSITORY = "vxti-glitch/metadata-photos-probe"
REF = "refs/heads/codex/metadata-editor-v2-remote-qa"
LABEL = "QA-Return-To:"


def recipient(message):
    """Only an exact opt-in on this commit activates a transfer. Never inherit it."""
    lines = [v for v in message.splitlines() if v.startswith(LABEL)]
    if not lines:
        return None
    if len(lines) == 1 and lines[0] == message.rstrip().splitlines()[-1]:
        match = re.fullmatch(LABEL + r" (age1pq1[0-9a-z]{1952})", lines[0])
        if match:
            return match[1]
    raise ValueError("Invalid QA return recipient")


def digest(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fetch_tool(scratch):
    archive = scratch / TOOL
    subprocess.run(
        [
            "curl",
            "-fsSL",
            "--proto",
            "=https",
            "--proto-redir",
            "=https",
            "--max-time",
            "60",
            "--retry",
            "2",
            "https://github.com/FiloSottile/age/releases/download/v1.4.0/" + TOOL,
            "-o",
            str(archive),
        ],
        check=True,
        timeout=200,
    )
    if digest(archive) != DIGEST:
        raise ValueError("Unexpected age download")
    exe = scratch / "age"
    with tarfile.open(archive, "r:gz") as ref:
        member = ref.getmember("age/age")
        if not member.isfile() or not 0 < member.size < 50 * 1024**2:
            raise ValueError("Unexpected age executable")
        with ref.extractfile(member) as stream:
            exe.write_bytes(stream.read())
    exe.chmod(0o700)
    return exe


def seal(ipa, target, public, tool):
    if target.exists() or target.suffix != ".age":
        raise ValueError("Output path must be fresh")
    before = digest(ipa)
    with TemporaryDirectory(dir=target.parent) as tmp:
        temp = Path(tmp) / "sealed"
        subprocess.run(
            [str(tool), "--encrypt", "-r", public, "-o", str(temp), str(ipa)],
            timeout=120,
            check=True,
        )
        with temp.open("rb") as source:
            if source.readline(64) != b"age-encryption.org/v1\n":
                raise ValueError("Not an age envelope")
        if temp.stat().st_size <= ipa.stat().st_size or digest(ipa) != before:
            raise ValueError("Invalid size or changed package")
        temp.rename(target)
    return digest(target)


def return_if_requested(root, ipa):
    message = subprocess.check_output(
        ["git", "show", "-s", "--format=%B", "HEAD"], cwd=root, text=True
    )
    public = recipient(message)
    if public is None:
        return {}
    if (
        os.environ.get("GITHUB_REPOSITORY") != REPOSITORY
        or os.environ.get("GITHUB_REF") != REF
        or os.environ.get("GITHUB_EVENT_NAME") != "push"
        or os.environ.get("QA_LANE") != "release"
        or os.environ.get("EDITOR_CI_HOST") != "github-hosted"
        or subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=root, text=True
        ).strip()
        != os.environ.get("GITHUB_SHA")
    ):
        raise ValueError("Unexpected private QA return context")
    target = root / "build/qa-transfer/verified.age"
    target.parent.mkdir(exist_ok=False)
    with TemporaryDirectory() as tmp:
        sealed = seal(ipa, target, public, fetch_tool(Path(tmp)))
    return dict(
        recipientSHA256=hashlib.sha256(public.encode("ascii")).hexdigest(),
        sealedSHA256=sealed,
    )
