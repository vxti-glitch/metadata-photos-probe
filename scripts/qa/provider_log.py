"""Python 3.12 · provider_log.py · count diagnostic categories on a disposable simulator."""

import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

_PATTERNS = {
    "sandbox": r"permission denied|operation not permitted|sandbox extension|deny\(",
    "coordinator": r"filecoordinat|file coordination",
    "provider": r"NSFileProviderErrorDomain|FPErrorDomain",
    "bookmark": r"bookmark|security.scope",
    "connection": r"interrupted|connection invalid|connection lost",
    "offline": r"not available offline|unavailable|timed? out|timeout",
    "unavailable": r"no such file|doesn.t exist|couldn.t be opened",
    "picked": r"didPickDocument|didPickURL|didSelectURL",
    "copy": r"copyItem|importDocument",
    "picker": r"documentpicker|documentbrowser",
    "completion": r"didPickDocumentsAt|didPickDocuments|didPickDocumentAt|didFinishPickingURL",
    "permission": r"failed to (?:issue|consume|create).*?(?:sandbox|extension|bookmark)|refused to issue|missing entitlement",
    "urlGrant": r"grant.*?(?:extension|read|url)|startAccessingSecurityScopedResource",
    "location": r"selectedItem|pickedItem|picked.*?url|selected.*?url",
    "dismiss": r"dismiss.*(browser|picker)|documentPickerWasCancelled",
    "waiting": r"stalled|unresponsive|request timed out|deadlock|hang detected",
    "materialization": r"materializ|not downloaded|dataless",
    "crash": r"SIGABRT|SIGSEGV|EXC_BAD_ACCESS|crashed",
}


def count(data):
    lines = data.splitlines()
    category = {k: len(re.findall(v, data, re.I)) for k, v in _PATTERNS.items()}
    errors = Counter(
        re.findall(
            r"\b(NSCocoaErrorDomain|NSFileProviderErrorDomain|NSPOSIXErrorDomain|FPErrorDomain) Code=(-?\d{1,6})\b",
            data,
        )
    )
    return dict(
        totalLines=len(lines),
        mentions=category,
        codes={f"{d}-{n}": c for (d, n), c in errors.most_common(12)},
    )


if __name__ == "__main__":
    assert (
        os.environ["EDITOR_CI_HOST"] == "github-hosted"
        and os.environ["EDITOR_REMOTE_QA"] == "1"
    )
    device = sys.argv[1]
    assert re.fullmatch("[A-Fa-f0-9-]{36}", device)
    predicate = 'process IN {"Runner","fileproviderd","FileProvider","DocumentsApp","DocumentManagerService","FileProviderUI"} OR subsystem BEGINSWITH "com.apple.FileProvider" OR subsystem BEGINSWITH "com.apple.DocumentManager"'
    raw = subprocess.run(
        [
            "xcrun",
            "simctl",
            "spawn",
            device,
            "log",
            "show",
            "--style",
            "compact",
            "--last",
            "10m",
            "--predicate",
            predicate,
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        check=True,
        timeout=120,
    )
    # Never serialize paths, raw logs, UI strings or values.
    (Path(os.environ["QA_PRIVATE"]) / "providers.json").write_text(
        json.dumps(count(raw.stdout.decode(errors="ignore")))
    )
