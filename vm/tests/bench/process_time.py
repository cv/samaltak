#!/usr/bin/env python3
"""Measure a command's wall time and peak RSS (Linux/macOS, Python 3.8+)."""
import argparse
import os
import signal
import sys
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, help="write 'wall_us peak_rss_kib' here on success")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="command and arguments after --")
    args = parser.parse_args()
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        parser.error("missing command")
    if sys.platform not in ("linux", "darwin") or sys.version_info < (3, 8):
        parser.error("requires Python 3.8+ on Linux or macOS")

    signals = (signal.SIGPIPE, signal.SIGXFSZ)
    try:
        start = time.perf_counter_ns()
        pid = os.posix_spawnp(command[0], command, os.environ, setsigdef=signals)
        _, status, usage = os.wait4(pid, 0)
        wall_us = (time.perf_counter_ns() - start) // 1000
        if status:
            if os.WIFSIGNALED(status):
                sig = os.WTERMSIG(status)
                print(f"{parser.prog}: {command[0]} killed by signal {sig}", file=sys.stderr)
                return 128 + sig
            code = os.WEXITSTATUS(status)
            print(f"{parser.prog}: {command[0]} exited with status {code}", file=sys.stderr)
            return code
        # Darwin reports bytes; Linux already reports KiB.
        peak_rss_kib = usage.ru_maxrss // 1024 if sys.platform == "darwin" else usage.ru_maxrss
        with open(args.output, "w", encoding="ascii") as output:
            print(wall_us, peak_rss_kib, file=output)
    except OSError as error:
        sys.exit(f"{parser.prog}: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
