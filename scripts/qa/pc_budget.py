"""Python 3.12 · pc_budget.py · Keep Windows QA and its children below foreground apps."""

from __future__ import annotations

import ctypes as c
import os
import subprocess
import time

MIB = 1024 * 1024
CPU_PERCENT = 15
_PRIORITY = getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0)
_JOB = None


class _Memory(c.Structure):
    _fields_ = [
        ("size", c.c_uint32),
        ("load", c.c_uint32),
        ("total", c.c_uint64),
        ("free", c.c_uint64),
        ("total_commit", c.c_uint64),
        ("commit", c.c_uint64),
        ("virtual", c.c_uint64 * 3),
    ]


class _Limits(c.Structure):
    _fields_ = [
        ("time", c.c_int64 * 2),
        ("flags", c.c_uint32),
        ("working_set", c.c_size_t * 2),
        ("active", c.c_uint32),
        ("affinity", c.c_size_t),
        ("priority", c.c_uint32),
        ("schedule", c.c_uint32),
        ("io", c.c_uint64 * 6),
        ("limits", c.c_size_t * 2),
        ("peak_process", c.c_size_t),
        ("peak_job", c.c_size_t),
    ]


class _Stats(c.Structure):
    _fields_ = [
        ("user", c.c_int64),
        ("kernel", c.c_int64),
        ("period", c.c_int64 * 2),
        ("faults", c.c_uint32),
        ("total", c.c_uint32),
        ("active", c.c_uint32),
        ("terminated", c.c_uint32),
    ]


def _function(name, result, *args):
    f = getattr(c.WinDLL("kernel32", use_last_error=True), name)
    f.restype, f.argtypes = result, args

    def invoke(*params):
        value = f(*params)
        if not value:
            raise c.WinError(c.get_last_error())
        return value

    return invoke


def _create_job():
    ptr, n = c.c_void_p, c.c_uint32
    job = _function("CreateJobObjectW", ptr, ptr, ptr)(None, None)
    try:
        set_info = _function("SetInformationJobObject", c.c_int, ptr, n, ptr, n)
        # The only member we enroll is this command-line controller. Its
        # non-inheritable handle bounds the lifetime of its children.
        limits = _Limits(flags=0x2000 | 0x20, priority=_PRIORITY)
        set_info(job, 9, c.byref(limits), c.sizeof(limits))
        rate = (n * 2)(1 | 4, CPU_PERCENT * 100)
        set_info(job, 15, c.byref(rate), c.sizeof(rate))
        current = _function("GetCurrentProcess", ptr)()
        _function("AssignProcessToJobObject", c.c_int, ptr, ptr)(job, current)
    except BaseException:
        _function("CloseHandle", c.c_int, ptr)(job)
        raise
    # Deliberately let the OS close this handle on process exit. Closing
    # this controller's job earlier would interrupt receipt generation.
    return job


def start():
    global _JOB
    for key in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
        os.environ[key] = "1"
    if os.name == "nt" and _JOB is None:
        _JOB = _create_job()
    return dict(
        cpuLimitPercent=CPU_PERCENT if _JOB else None,
        flutterWorkers=1,
        belowNormal=bool(_JOB),
        **sample(),
    )


def sample():
    if os.name != "nt":
        return {}
    mem = _Memory(size=c.sizeof(_Memory))
    _function("GlobalMemoryStatusEx", c.c_int, c.c_void_p)(c.byref(mem))
    stats = dict(availableMiB=mem.free // MIB, commitFreeMiB=mem.commit // MIB)
    if _JOB:
        ptr, n = c.c_void_p, c.c_uint32
        read = _function("QueryInformationJobObject", c.c_int, ptr, n, ptr, n, ptr)
        a, b = _Stats(), _Limits()
        read(_JOB, 1, c.byref(a), c.sizeof(a), None)
        read(_JOB, 9, c.byref(b), c.sizeof(b), None)
        stats.update(
            cpuSeconds=round((a.user + a.kernel) / 10_000_000, 2),
            activeProcesses=a.active,
            totalProcesses=a.total,
            peakCommitMiB=b.peak_job // MIB,
        )
    return stats


def ready(stage, limit=1800):
    """Back off before a heavy stage without counting wait as test time."""
    begin = time.monotonic()
    minimum = (
        1792
        if stage
        in ("ordinary", "stress", "detail", "matrix", "visual", "analysis", "quick")
        else 640
    )
    warned = False
    while True:
        info = sample()
        elapsed = time.monotonic() - begin
        if not info or (
            info["availableMiB"] >= minimum and info["commitFreeMiB"] >= minimum + 1024
        ):
            return dict(waitSeconds=round(elapsed, 2), **info)
        if elapsed >= limit:
            raise RuntimeError(
                "Paused before " + stage + " due to sustained PC memory pressure"
            )
        if not warned:
            print("Holding", stage, "for available RAM", minimum, "MiB", flush=True)
            warned = True
        time.sleep(10)
