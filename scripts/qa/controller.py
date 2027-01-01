"""Python 3.12 · controller.py · Local checks and the isolated QA push workflow."""

from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
import traceback
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import local
import receipts
import remote
import yaml
from local import ROOT, git, load, now, save
from plan import matrix

MODE = ".github/qa-mode.txt"
REF = "refs/heads/" + remote.BRANCH
URL = "https://github.com/" + remote.REPO + ".git"
REMOTE_MODES = "Quick Full Native Simulator Documents Startup Visual Video Media Keychain Performance Release Regression All".split()


def check_workflows(root):
    directory = root / ".github/workflows"
    approved = {"remote-qa.yml", "ios-editor.yml", "ios-probe.yml"}
    if (
        set(p.name for p in directory.iterdir() if p.suffix in (".yml", ".yaml"))
        != approved
    ):
        raise ValueError("Review new workflows before sending any QA pushes")
    for name in approved:
        y = yaml.load(
            (directory / name).read_text(encoding="utf8"), Loader=yaml.BaseLoader
        )
        trigger = y["on"]["push"]
        if name == "remote-qa.yml":
            if (
                list(y["on"]) != ["push"]
                or trigger != {"branches": [remote.BRANCH]}
                or y["permissions"] != {"contents": "read"}
                or set(y["jobs"]) != {"plan", "verify"}
                or any(k in y for k in ("secrets", "environment"))
            ):
                raise ValueError("Unexpected QA publish surface")
            if (
                y["jobs"]["plan"]["runs-on"] != "ubuntu-latest"
                or y["jobs"]["verify"]["runs-on"] != "${{ matrix.host }}"
            ):
                raise ValueError("Only standard hosted runners")
            for job in y["jobs"].values():
                for step in job["steps"]:
                    if "uses" in step and not re.fullmatch(
                        r"actions/(checkout|setup-python|cache|upload-artifact)@[a-f0-9]{40}",
                        step["uses"],
                    ):
                        raise ValueError("Unexpected workflow action")
                    if (
                        "checkout@" in step.get("uses", "")
                        and step.get("with", {}).get("persist-credentials") != "false"
                    ):
                        raise ValueError("Checkout credential persistence is forbidden")
            content = (directory / name).read_text(encoding="utf8")
            if re.search(
                r"\b(?:secrets|deployments|id-token)\b|github\.token|\b(?:git push|gh release)\b",
                content,
                re.I,
            ):
                raise ValueError("Unexpected QA privileges or publishing")
            for job in y["jobs"].values():
                if (
                    "environment" in job
                    or "permissions" in job
                    or "secrets" in job
                    or "uses" in job
                ):
                    raise ValueError("Unexpected QA job privileges")
                for step in job["steps"]:
                    if step.get("continue-on-error", "false") != "false":
                        raise ValueError("Required test failure cannot be ignored")
        elif trigger["branches"] != ["**", "!" + remote.BRANCH]:
            raise ValueError("Production workflow is not isolated")


def guard(s):
    if (
        s["dirty"]
        or s["branch"] != remote.BRANCH
        or not re.fullmatch("[0-9a-f]{40}", s["sha"])
    ):
        raise ValueError(
            "QA push requires a clean, reviewed commit on " + remote.BRANCH
        )
    for side in ([], ["--push"]):
        if git("remote", "get-url", *side, "--all", "github") != URL:
            raise ValueError("Unexpected repository destination")
    check_workflows(ROOT)
    public = json.loads(
        remote.checked(
            "gh",
            "api",
            "repos/" + remote.REPO,
            "--jq",
            "{visibility:.visibility,default:.default_branch,archived:.archived}",
        )
    )
    if (
        public["visibility"] != "public"
        or public["archived"]
        or public["default"] == remote.BRANCH
    ):
        raise ValueError("Public standard runners and a non-default QA branch required")
    pr = json.loads(
        remote.checked(
            "gh",
            "api",
            "repos/"
            + remote.REPO
            + "/pulls?state=open&head=vxti-glitch:"
            + remote.BRANCH,
            "--jq",
            "length",
        )
    )
    if pr:
        raise ValueError("An open pull request could trigger other workflows")
    head = git("ls-remote", "--refs", "github", REF).split()
    if len(head) != 2 or head[1] != REF:
        raise ValueError("QA branch missing")
    git("merge-base", "--is-ancestor", head[0], s["sha"])
    return head[0]


def select_mode(mode, initial):
    # The caller has already committed its reviewed code. Only the isolated
    # test-plan file is ever staged by this script. No amend or force push.
    previous = guard(initial)
    if local.source() != initial:
        raise ValueError("Workspace changed during preflight")
    current = (ROOT / MODE).read_text(encoding="utf8").strip()
    if current != mode or previous == initial["sha"]:
        if current != mode:
            (ROOT / MODE).write_text(mode + "\n", encoding="utf8", newline="\n")
            git(
                "commit",
                "--only",
                "-m",
                "Run isolated " + mode + " verification",
                "--",
                MODE,
            )
        else:
            git(
                "commit",
                "--allow-empty",
                "-m",
                "Repeat isolated " + mode + " verification",
            )
    latest = local.source()
    if (
        latest["dirty"]
        or latest["content"] != initial["content"]
        or git("diff", "--name-only", initial["sha"], latest["sha"]) not in ("", MODE)
        or git("show", latest["sha"] + ":" + MODE) != mode
    ):
        raise ValueError("Test plan must be the only change")
    return latest


def send(s, mode):
    if local.source() != s:
        raise ValueError("Workspace differs from tested commit")
    if guard(s) == s["sha"]:
        raise ValueError("Already pushed. Use -Resume")
    if git("show", s["sha"] + ":" + MODE) != mode:
        raise ValueError("Incorrect test plan")
    print("Sending", s["sha"], "only to", remote.BRANCH, "for", mode, flush=True)
    git(
        "-c",
        "push.followTags=false",
        "push",
        "--no-follow-tags",
        "--recurse-submodules=no",
        "github",
        s["sha"] + ":" + REF,
    )
    if not git("ls-remote", "--refs", "github", REF).startswith(s["sha"] + "\t"):
        raise ValueError("Remote QA revision changed")


def validate(folder, sha, mode):
    run = load(folder / "run.json")
    if run["head_sha"] != sha:
        raise ValueError("Run SHA mismatch")
    plan = matrix(mode)["include"]
    prefix = f'qa-{run["id"]}-{run["run_attempt"]}-'
    lanes = {prefix + j["host"] + "-" + j["lane"]: j for j in plan}
    jobs = {j["name"]: j["result"] for j in run["jobs"]}
    required = {"plan"} | {j["lane"] + " / " + j["host"] for j in plan}
    if (
        set(jobs) != required
        or len(jobs) != len(run["jobs"])
        or any(s != "success" for s in jobs.values())
    ):
        raise ValueError("Failed, duplicated or missing workflow job")
    if set(lanes) != {a["name"] for a in run["artifacts"]} or len(lanes) != len(
        run["artifacts"]
    ):
        raise ValueError("Wrong set of lane receipts")
    for label, job in lanes.items():
        directory = folder / label
        for filename in ("inventory", "summary"):
            data = load(directory / (filename + ".json"))
            if (
                data["GITHUB_SHA"] != sha
                or data["GITHUB_RUN_ID"] != str(run["id"])
                or data["GITHUB_RUN_ATTEMPT"] != str(run["run_attempt"])
                or data["QA_HOST"] != job["host"]
                or data["QA_LANE"] != job["lane"]
                or data["QA_MODE"] != job["mode"]
            ):
                raise ValueError("Wrong plan or unbound evidence")
        if (
            data["failedSignals"]
            or not data["phases"]
            or any(r["code"] for r in data["phases"].values())
        ):
            raise ValueError("A required check failed")
        receipts.verify(directory, job, data)
    return run["conclusion"] == "success"


def extract(folder):
    from frames import extract as get_frames

    count = 0
    for movie in sorted(folder.glob("qa-*/clips/*.mp4")):
        output = movie.parent.parent / "motion" / movie.stem
        item = get_frames(movie, output, 1600)
        captured = load(movie.parent.parent / "visual.json")[movie.stem]
        if item["decoded"] != int(captured["nb_read_frames"]):
            raise ValueError("Unexpected frame count")
        count += len(item["selected"])
    return count


def cli():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=("local", "remote", "everything"))
    parser.add_argument("mode")
    parser.add_argument("--revision")
    parser.add_argument("--run")
    parser.add_argument("--evidence", type=Path, default=ROOT / "build/qa-windows")
    for flag in ("plan", "offline", "resume"):
        parser.add_argument("--" + flag, action="store_true")
    options = parser.parse_args()
    source = local.source()
    if options.revision and source["sha"] != options.revision:
        raise ValueError("Provide the exact full SHA of this checkout")
    doLocal = options.target in ("local", "everything")
    doRemote = options.target in ("remote", "everything")
    choices = local.MODES if options.target == "local" else REMOTE_MODES
    if options.target == "everything":
        choices = ["Everything"]
    mode = next((m for m in choices if m.lower() == options.mode.lower()), None)
    if not mode:
        raise ValueError("Unknown test mode")
    if mode == "Everything":
        mode = "All"
    resume = options.resume or bool(options.run)
    if doRemote and options.offline and not options.plan:
        raise ValueError("Remote checks require GitHub")
    if options.run and not options.run.isdigit():
        raise ValueError("A numeric workflow run id is required")
    if doRemote:
        check_workflows(ROOT)
        if source["branch"] != remote.BRANCH:
            raise ValueError("Use the dedicated QA checkout")
    if options.plan:
        print(
            json.dumps(
                dict(
                    source=source,
                    local=local.local_plan(mode) if doLocal else [],
                    remote=matrix(mode)["include"] if doRemote else [],
                    resume=resume,
                ),
                indent=2,
            )
        )
        return 0
    base = options.evidence.resolve()
    if base.is_relative_to(ROOT) and not base.is_relative_to(ROOT / "build"):
        raise ValueError("Keep evidence outside tracked source")
    base.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(base).free < (4 if mode in {"All", "Full"} else 1) * 1024**3:
        raise OSError("Insufficient free space for new evidence")
    if doRemote:
        if resume:
            if source["dirty"] or git("show", source["sha"] + ":" + MODE) != mode:
                raise ValueError("Resume the exact clean QA revision and mode")
        else:
            source = select_mode(mode, source)
    stamp = (
        now().replace(":", "").replace("+0000", "Z")
        + "-"
        + source["sha"][:10]
        + "-"
        + options.target
        + "-"
        + mode
    )
    folder = base / stamp
    folder.mkdir(exist_ok=False)
    print("Evidence", folder, flush=True)
    receipt = dict(
        start=now(),
        target=options.target,
        mode=mode,
        source=source,
        complete=False,
        passed=False,
    )
    save(folder / "campaign.json", receipt)
    ok = True
    error = None
    if doLocal:
        try:
            ok = local.Windows(folder / "windows", mode, source, options.offline).run()
        except Exception as err:
            error = type(err).__name__ + " " + str(err)[:230]
            traceback.print_exc()
            ok = False
    if doRemote and (ok or resume):
        try:
            if not resume:
                send(source, mode)
            run_dir, collected = remote.collect(
                source["sha"], options.run or "find", folder
            )
            receipt["run"] = run_dir.name
            receipt["selectedFrames"] = extract(run_dir)
            ok = validate(run_dir, source["sha"], mode) and ok and collected
        except Exception as err:
            traceback.print_exc()
            error = type(err).__name__ + " " + str(err)[:230]
            ok = False
    elif doRemote:
        error = "Local verification failed before remote submission"
    receipt.update(finish=now(), passed=ok, complete=True, error=error)
    save(folder / "campaign.json", receipt)
    from report import build

    ok = build(folder) and ok
    print("QA", "PASS" if ok else "FAIL", folder / "QA-DASHBOARD.html", flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(cli())
