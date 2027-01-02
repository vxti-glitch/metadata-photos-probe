"""Python 3.11+ · remote.py · Verify branch/run binding and download only QA receipts."""

import json
import re
import subprocess
import sys
import time
from contextlib import contextmanager
from datetime import datetime
from hashlib import file_digest, sha256
from pathlib import Path
from tempfile import TemporaryDirectory, TemporaryFile
from zipfile import ZipFile

import pc_budget

ROOT = Path(__file__).resolve().parents[2]
REPO = "vxti-glitch/metadata-photos-probe"
BRANCH = "codex/metadata-editor-v2-remote-qa"
PATH = ".github/workflows/remote-qa.yml"
MAX_CAPACITY_ATTEMPTS = 5


def checked(*args):
    return subprocess.check_output(args, cwd=ROOT, timeout=180)


def api(route, *, output=None):
    for attempt in range(4):
        try:
            args = ("gh", "api", "repos/" + REPO + "/actions/" + route)
            if output is None:
                return checked(*args)
            output.seek(0)
            output.truncate()
            subprocess.run(args, cwd=ROOT, timeout=180, stdout=output, check=True)
            return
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


@contextmanager
def archive(item, folder):
    # gh writes directly to a local file. No ZIP or video-sized Python buffer.
    folder.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryFile(dir=folder.parent) as download:
        api(f'artifacts/{item["id"]}/zip', output=download)
        if download.tell() > 350 * 1024**2:
            raise ValueError("Oversized download")
        download.seek(0)
        if "sha256:" + file_digest(download, "sha256").hexdigest() != item["digest"]:
            raise ValueError("Incorrect artifact digest")
        download.seek(0)
        with ZipFile(download) as z:
            yield z


def unpack(z, member, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    digest = sha256()
    # Only complete, CRC-checked files can become durable evidence.
    with TemporaryDirectory(dir=path.parent) as scratch:
        staged = Path(scratch) / "member"
        with z.open(member) as source, staged.open("xb") as output:
            while chunk := source.read(256 * 1024):
                digest.update(chunk)
                output.write(chunk)
        if path.exists():
            with path.open("rb") as existing:
                if file_digest(existing, "sha256").digest() != digest.digest():
                    raise ValueError(f"Receipt changed for {path.name}")
        else:
            staged.rename(path)
    return digest.hexdigest()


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
        pc_budget.ready("download")
        with archive(item, folder) as z:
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
                if z.getinfo(f).file_size > 1024**2:
                    raise ValueError("Oversized receipt header")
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
                members[f] = unpack(z, f, folder / name / f)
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


CAPACITY_NOTICE = (
    "The job was not acquired by Runner of type hosted even after multiple attempts"
)


def capacity_only(run, jobs):
    # Cancellation alone is never permission to rerun a test. Qualify only the
    # provider's documented no-worker condition before the first step.
    if run["conclusion"] != "failure" or not (
        1 <= run["run_attempt"] < MAX_CAPACITY_ATTEMPTS
    ):
        return []
    blocked = [j for j in jobs if j["conclusion"] != "success"]
    for j in blocked:
        if (
            j["conclusion"] != "cancelled"
            or j.get("runner_id") != 0
            or j.get("steps") != []
            or j.get("runner_name") != ""
            or not re.fullmatch(r"[a-z-]+ / macos-(?:15|26)", j["name"])
            or j["labels"] != [j["name"].split(" / ")[1]]
            or j["run_id"] != run["id"]
            or j["run_attempt"] != run["run_attempt"]
            or not str(j["id"]).isdigit()
        ):
            return []
        endpoint = f"repos/{REPO}/check-runs/{j['id']}"
        if j.get("check_run_url") != "https://api.github.com/" + endpoint:
            return []
        notes = json.loads(checked("gh", "api", endpoint + "/annotations"))
        if [n["message"] for n in notes if n["annotation_level"] == "failure"] != [
            CAPACITY_NOTICE
        ]:
            return []
    return blocked


def resume_capacity(run, jobs):
    waiting = capacity_only(run, jobs)
    if not waiting:
        return False
    # Nothing else in this completed run failed. Do not rerun successful jobs.
    print("Retry only unassigned hosted jobs", [j["name"] for j in waiting], flush=True)
    args = ["--job", str(waiting[0]["id"])] if len(waiting) == 1 else ["--failed"]
    checked(
        "gh",
        "run",
        "rerun",
        "-R",
        REPO,
        *([] if len(waiting) == 1 else [str(run["id"])]),
        *args,
    )
    return True


def combine(previous, current, run_id, attempt):
    # Retain immutable successful siblings of a capacity retry. A mixed run
    # must never accept the result of a job that failed after commencing.
    if not previous:
        return current
    old = {j["name"]: j for j in previous}
    needed = {name for name, j in old.items() if j["conclusion"] != "success"}
    now = {j["name"]: j for j in current}
    if (
        not needed
        or len(previous) != len(old)
        or len(current) != len(now)
        or not needed <= now.keys() <= old.keys()
        or any(j["run_id"] != run_id or j["run_attempt"] != attempt for j in current)
    ):
        raise ValueError("Unexpected capacity retry selection")
    # The attempt API can duplicate completed siblings with new job IDs and
    # timestamps of record creation. Bind to their original execution instead.
    for name in now.keys() - needed:
        first = old[name]
        if (
            first.get("run_id") != run_id
            or first.get("status") != "completed"
            or not all(
                first.get(k)
                for k in (
                    "head_sha",
                    "runner_id",
                    "runner_name",
                    "labels",
                    "started_at",
                    "completed_at",
                    "steps",
                )
            )
            or any(
                first.get(k) != now[name].get(k)
                for k in (
                    "head_sha",
                    "status",
                    "conclusion",
                    "runner_id",
                    "runner_name",
                    "labels",
                    "started_at",
                    "completed_at",
                    "steps",
                )
            )
        ):
            raise ValueError("Unexpected repeat of completed job")
    return [now[j["name"]] if j["name"] in needed else j for j in previous]


def resumed_history(run_id, attempt, sha):
    # A resumed controller may first see attempt 2. Recover provenance only
    # for demonstrated hosted capacity failures. All other runs must supply
    # a complete single-attempt report.
    previous, missed = [], []
    if attempt > MAX_CAPACITY_ATTEMPTS:
        return [], []
    for number in range(1, attempt):
        path = f"runs/{run_id}/attempts/{number}"
        run = query(path)
        if (
            not match(run, sha)
            or run["id"] != int(run_id)
            or run["run_attempt"] != number
            or run["status"] != "completed"
        ):
            raise ValueError("Unrelated historical run")
        rows = query(path + "/jobs?per_page=100")["jobs"]
        previous = combine(previous, rows, run["id"], number)
        stopped = capacity_only(run, previous)
        if not stopped:
            return [], []
        missed.extend(
            dict(name=j["name"], attempt=number, url=j["html_url"]) for j in stopped
        )
    return previous, missed


def collect(sha, run_id, base, retry_capacity=False):
    if not re.fullmatch("[a-f0-9]{40}", sha):
        raise ValueError("Provide full revision")
    if run_id == "find":
        run_id = lookup(sha)
    if not run_id.isdigit():
        raise ValueError("Invalid run ID")
    previous = ""
    prior = []
    missed = []
    retry_at = 0
    retry_deadline = 0.0
    while True:
        run = query(f"runs/{run_id}")
        if not match(run, sha):
            raise ValueError("Wrong run, workflow, SHA or branch")
        if retry_at:
            if run["run_attempt"] < retry_at:
                if time.monotonic() > retry_deadline:
                    raise RuntimeError("Capacity retry not registered")
                time.sleep(8)
                continue
            if run["run_attempt"] != retry_at:
                raise ValueError("Unexpected simultaneous workflow attempt")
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
            if not prior and run["run_attempt"] > 1:
                prior, missed = resumed_history(run_id, run["run_attempt"], sha)
            jobs = combine(prior, jobs, run["id"], run["run_attempt"])
            if retry_capacity and resume_capacity(run, jobs):
                retry_at = run["run_attempt"] + 1
                retry_deadline = time.monotonic() + 240
                missed.extend(
                    [
                        dict(
                            name=j["name"], attempt=j["run_attempt"], url=j["html_url"]
                        )
                        for j in jobs
                        if j["conclusion"] != "success"
                    ]
                )
                prior = jobs
                previous = ""
                continue
            break
        time.sleep(27)
    folder = Path(base).resolve() / f'{run_id}-{run["run_attempt"]}'
    items = []
    for attempt in sorted({j["run_attempt"] for j in jobs}):
        items += retrieve(run | {"run_attempt": attempt}, folder)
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
                attempt=j["run_attempt"],
                steps=[(s["name"], s["conclusion"]) for s in j["steps"]],
            )
        )
    meta.update(jobs=details, artifacts=items, capacityRetries=missed)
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
