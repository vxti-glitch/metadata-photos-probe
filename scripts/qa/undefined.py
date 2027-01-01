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


def references_ubsan(obj):
    refs = subprocess.check_output(["xcrun", "nm", "-u", str(obj)], text=True)
    return "__ubsan_handle_" in refs


# Distinguish driver flag acceptance from frontend instrumentation.
# A Clang positive control must exhibit the symbols we are checking.
control = folder / "Arithmetic.c"
control.write_text("int divide(int a, int b) { return a / b; }\n")
obj = folder / "Arithmetic-c.o"
subprocess.run(
    ["xcrun", "clang", "-fsanitize=undefined", "-c", str(control), "-o", str(obj)],
    check=True,
    timeout=60,
)
if not references_ubsan(obj):
    raise ValueError("Expected Clang control was not instrumented")
available = test.returncode == 0 and references_ubsan(folder / "Arithmetic.o")
if available:
    (folder / "undefined-enabled").touch()
sources = subprocess.check_output(
    ["git", "ls-files", "Sources", "editor/ios/Runner"], text=True
)
c_units = sum(
    Path(p).suffix in {".c", ".cc", ".cpp", ".m", ".mm"} for p in sources.splitlines()
)
out = folder / "checks.json"
checks = json.loads(out.read_bytes()) if out.exists() else {}
checks["swiftUndefinedAvailable"] = available
checks["swiftDriverAcceptedUndefined"] = test.returncode == 0
checks["clangUndefinedControl"] = True
checks["trackedCSourceUnits"] = c_units
out.write_text(json.dumps(checks))
if c_units:
    raise ValueError("Review C-family sources for a separate instrumented build")
