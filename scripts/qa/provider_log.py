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
    "issue": r"failed to issue|refus(?:ing|ed) to issue",
    "missingEntitlement": r"missing entitlement",
    "createBookmark": r"fail.*creat.*bookmark|creat.*bookmark.*fail",
    "readBookmark": r"fail.*(consum|resolv).*bookmark|bookmark.*(denied|not found)",
    "sandboxGrant": r"fail.*(issu|consum|creat).*sandbox|sandbox.*(fail|missing)",
    "deniedExtension": r"fail.*(issu|consum|creat).*extension|denied.*extension",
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
        pickedContext=[
            {
                k: sum(
                    1
                    for line in lines[max(0, n - 10) : n + 11]
                    if re.search(pattern, line, re.I)
                )
                for k, pattern in _PATTERNS.items()
                if any(
                    re.search(pattern, line, re.I)
                    for line in lines[max(0, n - 10) : n + 11]
                )
            }
            for n in [
                i
                for i, s in enumerate(lines)
                if re.search(_PATTERNS["picked"], s, re.I)
            ][:12]
        ],
        codes={f"{d}-{n}": c for (d, n), c in errors.most_common(12)},
    )


if __name__ == "__main__":
    assert (
        os.environ["EDITOR_CI_HOST"] == "github-hosted"
        and os.environ["EDITOR_REMOTE_QA"] == "1"
    )
    device = sys.argv[1]
    assert re.fullmatch("[A-Fa-f0-9-]{36}", device)
    predicate = 'process IN {"Runner","PickerControl","fileproviderd","FileProvider","DocumentsApp","DocumentManagerService","FileProviderUI"} OR subsystem BEGINSWITH "com.apple.FileProvider" OR subsystem BEGINSWITH "com.apple.DocumentManager"'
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
