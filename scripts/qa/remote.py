"""Python 3.11+ · remote.py · Verify branch/run binding and download only QA receipts."""

import io
import json
import re
import subprocess
import sys
import time
from datetime import datetime
from hashlib import file_digest, sha256
from pathlib import Path
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[2]
REPO = "vxti-glitch/metadata-photos-probe"
BRANCH = "codex/metadata-editor-v2-remote-qa"
PATH = ".github/workflows/remote-qa.yml"


def checked(*args):
    return subprocess.check_output(args, cwd=ROOT, timeout=180)


def api(route):
    for attempt in range(4):
        try:
            return checked("gh", "api", "repos/" + REPO + "/actions/" + route)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if attempt == 3:
                raise
            time.sleep(4 * (attempt + 1))


def query(route):
    return json.loads(api(route))


def match(run, sha):
    return (
        run["head_sha"] == sha
        and run["path"] == PATH
        and run["head_branch"] == BRANCH
        and run["event"] == "push"
        and run["repository"]["full_name"] == REPO
    )


def lookup(sha):
    for _ in range(24):
        for run in query(f"runs?head_sha={sha}&branch={BRANCH}&per_page=20")[
            "workflow_runs"
        ]:
            if match(run, sha):
                return str(run["id"])
        time.sleep(5)
    raise RuntimeError("Expected workflow was not registered on the requested revision")


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        if path.read_bytes() != data:
            raise ValueError(f"Receipt changed for {path.name}")
    else:
        with path.open("xb") as file:
            file.write(data)


def allowed(name):
    return bool(
        re.fullmatch(
            r"(inventory|summary|tests|coverage|checks|visual|metrics|release|media)\.json"
            r"|screens/[a-z0-9-]{2,96}\.png|clips/[a-z0-9-]{2,96}\.mp4",
            name,
        )
    )


def recheck(folder, artifact):
    root = folder / artifact["name"]
    members = artifact.get("members", {})
    if not members or len(members) != artifact["files"]:
        raise ValueError("Missing per-file evidence hashes")
    actual = {
        f.relative_to(root).as_posix()
        for pattern in ("*.json", "screens/*", "clips/*")
        for f in root.glob(pattern)
        if f.is_file()
    }
    if set(members) != actual or not all(allowed(s) for s in members):
        raise ValueError("Unexpected or missing archived evidence")
    for name, expected in members.items():
        path = root / name
        if (
            path.is_symlink()
            or path.resolve().relative_to(folder.resolve()).as_posix()
            != artifact["name"] + "/" + name
        ):
            raise ValueError("Relocated archive entry")
        with path.open("rb") as f:
            if file_digest(f, "sha256").hexdigest() != expected:
                raise ValueError("Changed archived evidence " + name)


def retrieve(run, folder):
    key = f'{run["id"]}-{run["run_attempt"]}'
    result = []
    for item in query(f'runs/{run["id"]}/artifacts?per_page=100')["artifacts"]:
        name = item["name"]
        if not re.fullmatch(rf"qa-{key}-macos-(15|26)-[a-z-]+", name):
            continue
        if any(old["name"] == name for old in result):
            raise ValueError("Duplicate lane receipt")
        if item["expired"] or item["size_in_bytes"] > 350 * 1024**2:
            raise ValueError("Expired or oversized QA receipt")
        data = api(f'artifacts/{item["id"]}/zip')
        if "sha256:" + sha256(data).hexdigest() != item["digest"]:
            raise ValueError("Incorrect artifact digest")
        with ZipFile(io.BytesIO(data)) as z:
            filenames = z.namelist()
            if (
                not all(map(allowed, filenames))
                or len(filenames) != len(set(filenames))
                or len({n.casefold() for n in filenames}) != len(filenames)
                or sum(p.file_size for p in z.infolist()) > 500 * 1024**2
            ):
                raise ValueError("Unexpected archive content")
            for f in ("inventory.json", "summary.json"):
                if f not in filenames:
                    continue
                receipt = json.loads(z.read(f))
                if (
                    receipt["GITHUB_SHA"] != run["head_sha"]
                    or receipt["GITHUB_RUN_ID"] != str(run["id"])
                    or receipt["GITHUB_RUN_ATTEMPT"] != str(run["run_attempt"])
                    or name != f'qa-{key}-{receipt["QA_HOST"]}-{receipt["QA_LANE"]}'
                ):
                    raise ValueError("Mismatched receipt")
            if not ({"inventory.json", "summary.json"} & set(filenames)):
                raise ValueError("Missing identity")
            members = {}
            for f in filenames:
                content = z.read(f)
                write(folder / name / f, content)
                members[f] = sha256(content).hexdigest()
            result.append(
                dict(
                    name=name,
                    id=item["id"],
                    digest=item["digest"],
                    files=len(filenames),
                    members=members,
                )
            )
    return result


def collect(sha, run_id, base):
    if not re.fullmatch("[a-f0-9]{40}", sha):
        raise ValueError("Provide full revision")
    if run_id == "find":
        run_id = lookup(sha)
    if not run_id.isdigit():
        raise ValueError("Invalid run ID")
    previous = ""
    while True:
        run = query(f"runs/{run_id}")
        if not match(run, sha):
            raise ValueError("Wrong run, workflow, SHA or branch")
        jobs = query(f"runs/{run_id}/attempts/{run['run_attempt']}/jobs?per_page=100")[
            "jobs"
        ]
        status = " | ".join(
            j["name"]
            + " "
            + (
                j["conclusion"]
                or next(
                    (s["name"] for s in j["steps"] if s["status"] == "in_progress"),
                    j["status"],
                )
            )
            for j in jobs
        )
        if status != previous:
            print(run_id, sha[:7], status, flush=True)
            previous = status
        if run["status"] == "completed":
            break
        time.sleep(27)
    folder = Path(base).resolve() / f'{run_id}-{run["run_attempt"]}'
    items = retrieve(run, folder)
    meta = {
        k: run[k]
        for k in (
            "head_sha",
            "run_attempt",
            "id",
            "conclusion",
            "html_url",
            "created_at",
            "updated_at",
        )
    }
    meta["message"] = run["head_commit"]["message"].splitlines()[0]
    details = []
    for j in jobs:
        elapsed = 0
        if j["started_at"] and j["completed_at"]:
            elapsed = (
                datetime.fromisoformat(j["completed_at"])
                - datetime.fromisoformat(j["started_at"])
            ).total_seconds()
        details.append(
            dict(
                name=j["name"],
                url=j["html_url"],
                seconds=elapsed,
                result=j["conclusion"],
                steps=[(s["name"], s["conclusion"]) for s in j["steps"]],
            )
        )
    meta.update(jobs=details, artifacts=items)
    write(
        folder / "run.json",
        (json.dumps(meta, indent=2, ensure_ascii=True) + "\n").encode(),
    )
    index = []
    for report in sorted(folder.parent.glob("*-*/run.json")):
        o = json.loads(report.read_bytes())
        index.append(
            f'- [{o["id"]}.{o["run_attempt"]}]({o["html_url"]}) {o["head_sha"]} '
            f'{o["message"]} — {o["conclusion"]} · {len(o["artifacts"])} evidence sets'
        )
    (folder.parent / "history.md").write_text(
        "# QA runs\n\n" + "\n".join(index) + "\n", encoding="utf8"
    )
    print(
        run["html_url"], run["conclusion"], len(items), "verified artifacts in", folder
    )
    if run["conclusion"] != "success" or not items or len(items) != len(jobs) - 1:
        return folder, False
    return folder, True


if __name__ == "__main__":
    _, ok = collect(*sys.argv[1:])
    raise SystemExit(0 if ok else 1)
