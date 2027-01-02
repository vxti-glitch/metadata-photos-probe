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
import pc_budget
import receipts
import remote
import yaml
from local import ROOT, git, load, now, save
from plan import matrix

MODE = ".github/qa-mode.txt"
REF = "refs/heads/" + remote.BRANCH
URL = "https://github.com/" + remote.REPO + ".git"
REMOTE_MODES = "Quick Full Coverage Native Core Controls Diagnostics Modern ModernMedia Series Exchange AdmissionReplay RecoveryReplay Reopen Relaunch Upgrade Simulator Documents Reconnect Workspace Startup Compare Presentation Portrait Places Recovery Driven Visual Video Media Keychain Performance Release Regression All".split()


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
            uploads = [
                step
                for job in y["jobs"].values()
                for step in job["steps"]
                if step.get("uses", "").startswith("actions/upload-artifact@")
            ]
            reports = {
                f"build/qa-public/{k}.json"
                for k in (
                    "inventory",
                    "summary",
                    "tests",
                    "coverage",
                    "media",
                    "checks",
                    "metrics",
                    "release",
                    "visual",
                )
            } | {"build/qa-public/screens/*.png", "build/qa-public/clips/*.mp4"}
            if (
                len(uploads) != 2
                or set(uploads[0]["with"]["path"].splitlines()) != reports
            ):
                raise ValueError("QA uploads must follow the report allowlist")
            target = uploads[1]
            if (
                target.get("if")
                != "success() && matrix.lane == 'release' && contains(github.event.head_commit.message, 'QA-Return-To:')"
                or target["with"]
                != {
                    "name": "sealed-${{ github.run_id }}-${{ github.run_attempt }}-${{ github.sha }}",
                    "path": "build/qa-transfer/verified.age",
                    "retention-days": "1",
                    "compression-level": "0",
                    "if-no-files-found": "error",
                }
            ):
                raise ValueError("Only a requested, sealed QA package is eligible")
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


def check_driver_events(script):
    # The evidence channel accepts alphabetic stage names. Widget keys may
    # contain other characters, so use a separate literal label in that case.
    names = re.findall(r"""\b(?:tap|shot|stage|event)\(\s*['"]([^'"]+)['"]""", script)
    if not names:
        raise ValueError("Missing simulator event labels")
    for name in names:
        label = re.sub(r"\$(?:[A-Za-z]+|\{[A-Za-z.]+\})", "dynamic", name)
        if not re.fullmatch("[a-zA-Z-]{1,64}", label):
            raise ValueError(
                "Use an alphabetic event label and pass the widget key separately"
            )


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
    check_driver_events(
        (ROOT / "editor/test/qa/driven.dart").read_text(encoding="utf-8")
    )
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
    return receipts.validate(folder, sha, mode)


def extract(folder):
    from frames import extract as get_frames

    count = 0
    for movie in sorted(folder.glob("qa-*/clips/*.mp4")):
        output = movie.parent.parent / "motion" / movie.stem
        pc_budget.ready("frames")
        item = get_frames(movie, output)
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
    limits = pc_budget.start()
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
        pcBudget=limits,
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
                source["sha"], options.run or "find", folder, retry_capacity=not resume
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
    try:
        receipt["seal"] = receipts.seal(folder, receipt)
    except (ValueError, OSError, TypeError, KeyError) as err:
        ok = False
        error = error or type(err).__name__ + " " + str(err)[:230]
        traceback.print_exc()
    receipt.update(
        finish=now(), passed=ok, complete=True, error=error, pcEnd=pc_budget.sample()
    )
    save(folder / "campaign.json", receipt)
    from report import build

    ok = build(folder) and ok
    print("QA", "PASS" if ok else "FAIL", folder / "QA-DASHBOARD.html", flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(cli())
