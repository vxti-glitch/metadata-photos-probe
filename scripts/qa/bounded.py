"""Python 3 · bounded.py · stop one stalled hosted process group with targeted diagnostics."""

import os
import signal
import subprocess
import sys


def bounded(seconds, command):
    if sys.platform != "darwin" or os.environ.get("GITHUB_ACTIONS") != "true":
        raise ValueError("This timeout controller is for isolated macOS checks.")
    with subprocess.Popen(command, start_new_session=True) as child:
        try:
            return child.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            print("TimeoutError: isolated diagnostic limit reached", file=sys.stderr)
            for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(child.pid, sig)
                except ProcessLookupError:
                    break
                try:
                    child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
                if child.poll() is not None:
                    break
            return 124


if __name__ == "__main__":
    raise SystemExit(bounded(int(sys.argv[1]), sys.argv[2:]))
