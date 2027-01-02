"""Python 3 · sanitizers.py · Prove ASan/TSan linked to the executed test bundle."""

import json
import os
import subprocess
import sys
from pathlib import Path

tool = sys.argv[1]
symbol = {"address": "asan", "thread": "tsan", "undefined": "ubsan"}[tool]
apps = list(Path(sys.argv[2]).rglob("*.xctest/Contents/MacOS/*PackageTests"))
if len(apps) != 1:
    raise ValueError("Missing single sanitizer bundle")
headers = subprocess.check_output(["xcrun", "otool", "-L", apps[0]], text=True)
symbols = subprocess.check_output(["xcrun", "nm", "-u", apps[0]], text=True)
if not ("libclang_rt." + symbol in headers and "__" + symbol + "_" in symbols):
    raise ValueError("Missing instrumentation")
out = Path(os.environ["QA_PRIVATE"]) / "checks.json"
data = json.loads(out.read_text()) if out.exists() else {}
readback = json.loads(
    (out.parent / ("read-" + tool + ".log")).read_text().strip().splitlines()[-1]
)
data[tool] = dict(runtimeLinked=True, instrumented=True, readback=readback)
out.write_text(json.dumps(data))
