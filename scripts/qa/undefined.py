"""Python 3 · undefined.py · query selected Swift compiler instead of assuming Clang support."""

import json
import os
import subprocess
from pathlib import Path

folder = Path(os.environ["QA_PRIVATE"])
source = folder / "Arithmetic.swift"
source.write_text("func divide(_ a:Int, _ b:Int) -> Int { a / b }\n")
test = subprocess.run(
    [
        "xcrun",
        "swiftc",
        "-sanitize=undefined",
        "-emit-object",
        str(source),
        "-o",
        str(folder / "Arithmetic.o"),
    ],
    text=True,
    capture_output=True,
    timeout=90,
)
if test.returncode:
    diagnostic = test.stderr.lower()
    if "undefined" not in diagnostic or not any(
        word in diagnostic
        for word in (
            "unsupported",
            "invalid value",
            "not supported",
            "does not support",
            "unknown argument",
            "not a valid",
        )
    ):
        raise RuntimeError("Unexpected diagnostic while probing Swift instrumentation")
else:
    (folder / "undefined-enabled").touch()
out = folder / "checks.json"
checks = json.loads(out.read_bytes()) if out.exists() else {}
checks["swiftUndefinedAvailable"] = test.returncode == 0
checks["compiledCSourceTargets"] = 0
out.write_text(json.dumps(checks))
