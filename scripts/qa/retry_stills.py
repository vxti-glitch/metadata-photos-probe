"""Python 3.12 · retry_stills.py · Compare host-side Flutter retry cases on a disposable Mac."""

import os
from pathlib import Path

from local import flutter_cases
from PIL import Image, ImageStat

# Use stable local names and transmit only a numbered verdict. No event text or
# unknown paths are ever serialized to the public artifact.
CASES = (
    *(
        f"retry_scope_test.dart::A retry of failed files honors pause on error {v}"
        for v in ("true", "false")
    ),
    *(
        f"retry_scope_test.dart::A {v} pause during retries leaves the rest for Retry"
        for v in ("manual", "background", "memory")
    ),
    *(
        f"retry_scope_test.dart::Only the last failed file is running in recovery {i} (variant: TargetPlatform.iOS)"
        for i in (1, 11)
    ),
    *(
        f"save_journal_outcomes_test.dart::A local activity write failure preserves the Files outcome canceled {v}"
        for v in ("false", "true")
    ),
    "save_journal_outcomes_test.dart::Warn again if the same recovered copy acquires a limitation",
    *(
        f"bridge_contract_test.dart::Resolve just the reviewed Files attempt (legacy {v})"
        for v in ("true", "false")
    ),
    "bridge_contract_test.dart::version and envelope are strict on the workspace channel",
    "bridge_contract_test.dart::generated request carries typed fields and checks the response identity",
    "bridge_contract_test.dart::recovery binds the original, permits picker cancellation and rejects stale replies",
    "bridge_contract_test.dart::a different output cannot satisfy verification",
    "retry_scope_test.dart::A missing source after the current file cannot be paused",
    *(
        f"handoff_contrast_test.dart::Filled actions stay legible during delivery dark {d} (variant: TargetPlatform.iOS)"
        for d in ("false", "true")
    ),
    *(
        f"journal_boundaries_test.dart::Rejected {action} stays rolled back after an unrelated save and restart"
        for action in ("preference", "workflow", "updates")
    ),
    *(
        f"journal_boundaries_test.dart::After opt-out discard an automatic update response, failure {v}"
        for v in ("true", "false")
    ),
    "journal_boundaries_test.dart::An interrupted update request stays retryable and a saved dismissal is per build",
    "journal_boundaries_test.dart::A startup and database failure stay separate in the shared report",
    "journal_boundaries_test.dart::A preset clock window survives JSON while an unreviewed nested field stops import",
    *(
        f"undo_review_test.dart::Undo preset restores the review gate for {v}"
        for v in ("missing camera", "incompatible default")
    ),
    "undo_review_test.dart::Adjusted names require review until the exact other reservation is restored",
    *(
        f"journal_boundaries_test.dart::A new request wins after a pending update is canceled by reset {v}"
        for v in ("true", "false")
    ),
    *(
        f"undo_review_test.dart::Confirm a name collision before processing, initial {v}"
        for v in ("true", "false")
    ),
    "saved_input_edges_test.dart::Require agreement between GPS tag components and their references",
    "saved_input_edges_test.dart::Quarantine invalid, repeated and excess places with no change on reopening",
    "saved_input_edges_test.dart::Reject impossible capture and sampling constraints before drawing",
    "saved_input_edges_test.dart::Resampling replaces stale hardware tags but respects an explicit keep",
    "saved_input_edges_test.dart::Recover a single historic preset record and isolate a damaged queue",
    "saved_input_edges_test.dart::Batch counts distinguish waiting rows from files needing attention",
)
SIZES = {
    "last-retry-1": (563, 1001),
    "undo-camera": (590, 1278),
    "undo-default": (590, 1278),
    "last-retry-11": (1278, 590),
    **{
        f"contrast-{theme}-{state}": (563, 1001) for theme in (2, 3) for state in (0, 1)
    },
}


def publish(private, target):
    target.mkdir(exist_ok=True, parents=True)
    for index, size in SIZES.items():
        file = private / "retry-view" / "states" / f"{index}.png"
        if (
            file.is_symlink()
            or file.resolve().parent != private.resolve() / "retry-view" / "states"
        ):
            raise ValueError("Unexpected panel link")
        with Image.open(file, formats=["PNG"]) as image:
            if image.size != size or getattr(image, "is_animated", False):
                raise ValueError("Unexpected panel bounds")
            picture = image.convert("RGB")
            if max(ImageStat.Stat(picture).stddev) < 5:
                raise ValueError("Blank retry view")
            picture.info.clear()
            picture.save(target / f"retry-{index}.png")
    rows, ok = flutter_cases(private / "retry.events")
    verify(rows, ok)


def verify(rows, ok):
    if len(rows) != len(CASES) or set(dict(rows)) != set(CASES):
        raise ValueError("Incomplete or unrecognized retry case list")
    lookup = dict(rows)
    for i, name in enumerate(CASES):
        mark = "CHECK" if lookup[name] == "passed" else "MISS"
        print(f"QA_{mark} retry-case-{i}")
    if not ok or set(lookup.values()) != {"passed"}:
        raise ValueError("One or more retry tests did not pass")


if __name__ == "__main__":
    if (
        os.environ["EDITOR_CI_HOST"] != "github-hosted"
        or os.environ["QA_MODE"] != "Workspace"
    ):
        raise SystemExit("Disposable workspace only")
    private = Path(os.environ["QA_PRIVATE"])
    publish(private, private.parent / "qa-public" / "screens")
