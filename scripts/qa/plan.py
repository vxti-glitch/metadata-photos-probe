"""Python 3 · plan.py · Map versioned QA modes to standard hosted runners only."""

import json
from pathlib import Path


# Required view order within the disposable workflow. Both the Mac
# verifier and the local evidence reader reject a duplicated or skipped state.
SERIES_REVIEWS = (
    "check-sample-lenses",
    "check-visible-favorite",
    "view-recent-favorite",
    "check-fractional-ultra",
    "check-fractional-tele",
    "view-fractional-zoom",
    "check-fractional-saved",
    "view-fractional-default",
    "check-privacy-original",
    "view-removal-original",
    "check-compared-copy",
    "view-result-comparison",
    "check-compare-changes-only",
    "view-result-retained",
    "check-compared-receipt-intact",
    "check-brief-cause",
    "view-retry-running",
    "check-retry-running",
    "check-single-recovered",
)


REOPEN_REVIEWS = (
    "check-deferred-readback",
    "step-opensettings",
    "step-localprojectsrow",
    "view-projects-resume",
    "step-resumestoredbatch",
    "view-reopened-results",
    "check-pending-results",
    "step-exportreadybatchcopies",
    "view-before-recheck",
    "view-after-recheck",
    "check-readback-without-save",
    "check-fresh-review",
    "step-backtohome",
    "check-length-readback",
    "check-distinct-readback",
    "step-resumehome",
    "view-interrupted",
)


def series_checks(events, screens=None):
    return _ordered_checks(events, screens, SERIES_REVIEWS, "workflows")


def reopen_checks(events, screens=None):
    return _ordered_checks(events, screens, REOPEN_REVIEWS, "restart")


def _ordered_checks(events, screens, sequence, phase):
    if tuple(e for e in events if e in sequence) != sequence:
        return False
    if screens is None:
        return True
    expected = {
        phase + "-" + e.removeprefix("view-") for e in sequence if e.startswith("view-")
    }
    return expected.issubset(screens)


DISPLAYS = {
    "small": ["dark", "accessibility-medium"],
    "standard": ["light", "large"],
    "pro": ["light", "extra-extra-extra-large"],
    "max": ["dark", "accessibility-large"],
}


def matrix(mode):
    if mode == "Reopen":
        return {
            "include": [
                matrix("Keychain")["include"][0],
                matrix("Presentation")["include"][0],
                next(
                    j
                    for j in matrix("Modern")["include"]
                    if j["lane"] == "interruption"
                ),
            ]
        }
    if mode == "RecoveryReplay":
        return {
            "include": [
                j
                for task in ("Keychain", "Reconnect", "Presentation", "Recovery")
                for j in matrix(task)["include"]
            ]
        }
    if mode == "AdmissionReplay":
        return {
            "include": [
                matrix(task)["include"][0]
                for task in ("Keychain", "Reconnect", "Presentation", "Documents")
            ]
        }
    if mode == "Relaunch":
        return {
            "include": [
                j
                for task in (
                    "Series",
                    "Reconnect",
                    "Upgrade",
                    "Presentation",
                    "Portrait",
                    "Layout",
                )
                for j in matrix(task)["include"]
            ]
        }
    if mode == "Reconnect":
        return {
            "include": [dict(host="macos-26", lane="reconnect", mode=mode, timeout=50)]
        }
    if mode == "Portrait":
        return {
            "include": [
                dict(
                    host="macos-15",
                    lane="presentation",
                    mode="Presentation",
                    timeout=55,
                )
            ]
        }
    if mode == "Presentation":
        return {
            "include": [
                dict(host="macos-26", lane="presentation", mode=mode, timeout=55)
            ]
        }
    if mode == "Coverage":
        return {
            "include": [matrix("Quick")["include"][0], *matrix("Layout")["include"]]
        }
    if mode == "Upgrade":
        return {
            "include": [
                dict(host="macos-15", lane="upgrade", mode="Driven", timeout=65)
            ]
        }
    if mode == "Exchange":
        return {
            "include": [
                matrix("Core")["include"][1],
                next(
                    j for j in matrix("Regression")["include"] if j["lane"] == "places"
                ),
            ]
        }
    # Shared modes expand to the same isolated, bounded jobs as targeted runs.
    if mode in {"Full", "All", "Regression", "Video", "Keychain", "Core"}:

        def job(lane, task, minutes=40, host="macos-15"):
            return dict(host=host, lane=lane, mode=task, timeout=minutes)

        if mode == "Keychain":
            return {"include": [job("simulator", "Keychain")]}
        if mode == "Video":
            return {
                "include": [
                    job("native", "Controls"),
                    job("series", "Workflows"),
                    job("corpus", "Media"),
                ]
            }
        suite = [job("native", "Controls"), job("simulator", "Simulator", 75)]
        if mode == "Core":
            return {"include": suite}
        suite.extend(
            [
                job("places", "Places", 55),
                job("corpus", "Media"),
                job("interruption", "Driven", 50),
                job("series", "Workflows", 50),
            ]
        )
        if mode != "Regression":
            suite.extend(
                [
                    job("release", "Release"),
                    job("sanitizers", "Diagnostics", 45, "macos-26"),
                    job("profile", "Performance", 50),
                ]
            )
        if mode == "All":
            suite.extend(matrix("Reconnect")["include"])
            suite.extend(matrix("Presentation")["include"])
            suite.extend(matrix("Portrait")["include"])
            suite.extend(matrix("Upgrade")["include"])
            suite.extend(matrix("Modern")["include"])
            suite.extend(matrix("Documents")["include"])
        suite.extend(matrix("Visual" if mode == "All" else "Layout")["include"])
        return {"include": suite}
    if mode == "ModernMedia":
        return {
            "include": [dict(host="macos-26", lane="corpus", mode="Media", timeout=40)]
        }
    if mode == "Series":
        return {
            "include": [
                dict(host="macos-15", lane="series", mode="Workflows", timeout=50)
            ]
        }
    if mode == "Modern":
        # Exercise the newer ImageIO implementation with the same native
        # transactions and rerun the interrupted queue on iOS 26.5.
        return {
            "include": [
                dict(host="macos-26", lane="native", mode="Controls", timeout=40),
                dict(host="macos-26", lane="corpus", mode="Media", timeout=40),
                dict(host="macos-26", lane="interruption", mode="Driven", timeout=50),
            ]
        }
    if mode == "Places":
        return {
            "include": [dict(host="macos-15", lane="places", mode=mode, timeout=55)]
        }
    if mode == "Compare":
        return {
            "include": [
                *matrix("Documents")["include"],
                dict(
                    host="macos-15", lane="provider", mode="PickerControl", timeout=42
                ),
            ]
        }
    if mode == "Startup":
        return {
            "include": [
                dict(host="macos-15", lane="pro", mode="Visual", timeout=34),
                *matrix("Documents")["include"],
            ]
        }
    if mode in {"Visual", "Layout"}:
        return {
            "include": [
                dict(host="macos-15", lane=role, mode="Visual", timeout=34)
                for role in (
                    ("small", "standard", "pro", "max")
                    if mode == "Visual"
                    else ("small",)
                )
            ]
        }
    if mode in {"Followup", "Access"}:
        return {
            "include": [
                dict(
                    host="macos-15",
                    lane="simulator",
                    mode="Documents" if mode == "Access" else "Pickers",
                    timeout=45,
                ),
                dict(host="macos-15", lane="small", mode="Visual", timeout=34),
            ]
        }
    if mode == "Analysis":
        return {
            "include": [
                dict(host="macos-15", lane="corpus", mode="Media", timeout=30),
                dict(host="macos-15", lane="small", mode="Visual", timeout=34),
            ]
        }
    if mode == "Recovery":
        return {
            "include": [
                dict(host="macos-15", lane="interruption", mode="Driven", timeout=43),
                dict(host="macos-15", lane="series", mode="Workflows", timeout=40),
            ]
        }
    if mode == "Inventory":
        return {
            "include": [
                dict(host=f"macos-{version}", lane="inventory", mode=mode, timeout=10)
                for version in (15, 26)
            ]
        }
    lanes = {
        "Quick": ["native"],
        "Media": ["corpus"],
        "Release": ["release"],
        "Instrumented": ["release", "sanitizers"],
        "Native": ["native"],
        "Controls": ["native", "sanitizers"],
        "Diagnostics": ["sanitizers"],
        "Simulator": ["simulator"],
        "Admission": ["simulator"],
        "Performance": ["profile"],
        "Documents": ["simulator"],
        "Workspace": ["simulator"],
        "Pickers": ["simulator"],
        "Journeys": ["simulator"],
        "Driven": ["simulator"],
        "Workflows": ["simulator"],
    }
    if mode not in lanes:
        raise ValueError("Unknown QA mode")
    return {
        "include": [
            dict(
                host="macos-26"
                if lane == "sanitizers"
                or mode in ("Admission", "Documents", "Workspace")
                else "macos-15",
                lane=lane,
                mode=mode,
                timeout=50 if lane in {"simulator", "profile"} else 30,
            )
            for lane in lanes[mode]
        ]
    }


if __name__ == "__main__":
    print("jobs=" + json.dumps(matrix(Path(".github/qa-mode.txt").read_text().strip())))
