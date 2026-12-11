#!/usr/bin/env python3
"""Measure Light Stats physical memory, heap allocations, and CPU across UI states.

Verifies the installed `/Applications/Light Stats.app` Release binary across three
operating states:
  1. `hidden_idle`          — menu-bar idle with zero loaded popover windows
  2. `window_open`          — floating popover active (`KeyablePanel` verified in heap)
  3. `post_close_reclaimed` — after closing the popover and draining idle teardown

Usage:
    python3 script/verify-footprint.py
    python3 script/verify-footprint.py --trials 5 --relaunch
    python3 script/verify-footprint.py --mode idle --max-idle-mb 30
    python3 script/verify-footprint.py --json --max-idle-mb 30 --max-open-mb 65 --max-reclaimed-mb 45
"""

from __future__ import annotations

import argparse
import json
import os
import re
import statistics
import subprocess
import sys
import time
from typing import Any

APP_PATH = "/Applications/Light Stats.app"
MAIN_EXEC_PREFIX = f"{APP_PATH}/Contents/MacOS/Light Stats"
APPEX_SUBSTRING = f"{APP_PATH}/Contents/PlugIns/FinderMenuExtension.appex"


def parse_size_bytes(raw: str) -> int:
    text = raw.strip()
    match = re.match(r"^([0-9.]+)\s*(B|KB|MB|GB)$", text)
    if not match:
        return 0
    value = float(match.group(1))
    unit = match.group(2)
    multiplier = {"B": 1, "KB": 1024, "MB": 1024 ** 2, "GB": 1024 ** 3}[unit]
    return int(value * multiplier)


def host_context() -> dict[str, Any]:
    uptime_out = subprocess.check_output(["uptime"], text=True).strip()
    cores_out = subprocess.check_output(["sysctl", "-n", "hw.ncpu"], text=True).strip()
    return {
        "uptime": uptime_out,
        "logical_cores": int(cores_out) if cores_out.isdigit() else cores_out,
    }


def find_processes() -> tuple[int, list[int], list[int]]:
    out = subprocess.check_output(["ps", "-axo", "pid,ppid,args"], text=True)
    main_pid: int | None = None
    appex_pids: list[int] = []
    rows: list[tuple[int, int, str]] = []
    for line in out.strip().splitlines()[1:]:
        parts = line.strip().split(None, 2)
        if len(parts) < 3:
            continue
        pid, ppid, args = int(parts[0]), int(parts[1]), parts[2]
        rows.append((pid, ppid, args))
        if args.startswith(MAIN_EXEC_PREFIX):
            main_pid = pid
        elif APPEX_SUBSTRING in args:
            appex_pids.append(pid)
    if main_pid is None:
        raise RuntimeError(f"Light Stats is not running from {APP_PATH}")
    children = [pid for (pid, ppid, _) in rows if ppid == main_pid]
    return main_pid, sorted(appex_pids), sorted(children)


def read_footprint_bytes(pid: int) -> int:
    out = subprocess.check_output(
        ["footprint", str(pid)],
        text=True,
        stderr=subprocess.DEVNULL,
    )
    for line in out.splitlines():
        match = re.search(r"Footprint:\s*([0-9.]+\s*(?:B|KB|MB|GB))", line)
        if match:
            return parse_size_bytes(match.group(1))
    raise RuntimeError(f"Unable to parse footprint output for PID {pid}")


def sample_top_2s(pid: int) -> dict[str, Any]:
    out = subprocess.check_output(
        ["top", "-pid", str(pid), "-l", "2", "-s", "2", "-stats", "pid,cpu,csw,idlew,th"],
        text=True,
    )
    samples: list[tuple[float, int, int, int]] = []
    for line in out.splitlines():
        parts = line.strip().split()
        if len(parts) == 5 and parts[0] == str(pid):
            cpu = float(parts[1])
            csw = int(parts[2].rstrip("+-"))
            idlew = int(parts[3].rstrip("+-"))
            threads = int(parts[4].split("/")[0])
            samples.append((cpu, csw, idlew, threads))
    if len(samples) < 2:
        raise RuntimeError(f"Unexpected top sample format for PID {pid}")
    (_, csw0, idlew0, _) = samples[0]
    (cpu1, csw1, idlew1, th1) = samples[1]
    return {
        "cpu_pct": cpu1,
        "delta_csw_2s": csw1 - csw0,
        "delta_idlew_2s": idlew1 - idlew0,
        "threads": th1,
    }


def inspect_heap(pid: int) -> dict[str, Any]:
    out = subprocess.check_output(
        ["heap", "-s", str(pid)],
        text=True,
        stderr=subprocess.DEVNULL,
    )
    nodes = 0
    total_bytes = 0
    panel_instances = 0
    for line in out.splitlines():
        header = re.search(r"All zones:\s*(\d+)\s+nodes\s+\((\d+)\s+bytes\)", line)
        if header:
            nodes = int(header.group(1))
            total_bytes = int(header.group(2))
        stripped = line.strip()
        if "KeyablePanel" in stripped and not stripped.startswith("KeyablePanel."):
            parts = stripped.split()
            if len(parts) >= 4 and parts[0].isdigit() and parts[3] in (
                "KeyablePanel",
                "Light_Stats.KeyablePanel",
            ):
                panel_instances += int(parts[0])
    return {
        "heap_nodes": nodes,
        "heap_live_mb": round(total_bytes / (1024 * 1024), 2),
        "keyable_panel_instances": panel_instances,
    }


def relaunch_app(settle_seconds: float = 8.0) -> None:
    if not os.path.isdir(APP_PATH):
        raise FileNotFoundError(f"{APP_PATH} not found; run ./script/local-run.sh first")
    subprocess.run(["pkill", "-9", "-x", "Light Stats"], check=False)
    time.sleep(1.0)
    subprocess.check_call(["open", APP_PATH])
    time.sleep(settle_seconds)


def open_popover_and_verify(pid: int) -> None:
    subprocess.check_call(["open", APP_PATH])
    time.sleep(1.5)
    heap_info = inspect_heap(pid)
    if heap_info["keyable_panel_instances"] <= 0:
        raise RuntimeError(
            "Popover did not instantiate KeyablePanel on reopen; refusing to record idle as window_open"
        )


def close_popover_and_verify(pid: int) -> None:
    subprocess.run(
        ["osascript", "-e", 'tell application "Finder" to activate'],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        time.sleep(0.5)
        if inspect_heap(pid)["keyable_panel_instances"] == 0:
            time.sleep(0.4)
            return
    raise RuntimeError("KeyablePanel remained in heap 5s after deactivating Light Stats")


def measure_phase(label: str, trials: int) -> dict[str, Any]:
    main_pid0, _, _ = find_processes()
    runs: list[dict[str, Any]] = []
    errors = 0

    for idx in range(trials):
        try:
            main_pid, appex_pids, child_pids = find_processes()
            if main_pid != main_pid0:
                errors += 1
            main_fp = read_footprint_bytes(main_pid)
            ext_fp = sum(read_footprint_bytes(p) for p in appex_pids)
            child_fp = 0
            for child_pid in child_pids:
                try:
                    child_fp += read_footprint_bytes(child_pid)
                except Exception:
                    pass
            top_stats = sample_top_2s(main_pid)
            runs.append({
                "trial": idx + 1,
                "process_count": 1 + len(appex_pids) + len(child_pids),
                "child_count": len(child_pids),
                "main_footprint_mb": round(main_fp / (1024 * 1024), 2),
                "group_footprint_mb": round((main_fp + ext_fp + child_fp) / (1024 * 1024), 2),
                **top_stats,
            })
        except Exception as exc:
            errors += 1
            print(f"[{label}] trial {idx + 1} error: {exc}", file=sys.stderr)

    if not runs:
        raise RuntimeError(f"No valid trials collected for phase {label}")

    heap_stats = inspect_heap(main_pid0)

    def summarize(metric: str) -> dict[str, Any]:
        values = [float(item[metric]) for item in runs]
        return {
            "median": round(statistics.median(values), 2),
            "min": round(min(values), 2),
            "max": round(max(values), 2),
            "runs": values,
        }

    return {
        "label": label,
        "trials": trials,
        "errors": errors,
        "pid": main_pid0,
        **heap_stats,
        "main_footprint_mb": summarize("main_footprint_mb"),
        "group_footprint_mb": summarize("group_footprint_mb"),
        "process_count": summarize("process_count"),
        "child_count": summarize("child_count"),
        "cpu_pct": summarize("cpu_pct"),
        "delta_csw_2s": summarize("delta_csw_2s"),
        "delta_idlew_2s": summarize("delta_idlew_2s"),
        "threads": summarize("threads"),
    }


def format_table(phases: dict[str, dict[str, Any]], host: dict[str, Any]) -> str:
    lines = [
        f"Host: {host['logical_cores']} cores | {host['uptime']}",
        "",
        f"{'Phase':<22} {'Main MB (med [range])':<26} {'Group MB (med)':<16} {'Heap MB':<10} {'CPU % (med [range])':<22} {'Panel':<6} {'Err':<4}",
        "-" * 110,
    ]
    for name, data in phases.items():
        m = data["main_footprint_mb"]
        g = data["group_footprint_mb"]
        c = data["cpu_pct"]
        main_str = f"{m['median']:.2f} [{m['min']:.2f}-{m['max']:.2f}]"
        group_str = f"{g['median']:.2f}"
        cpu_str = f"{c['median']:.2f}% [{c['min']:.2f}-{c['max']:.2f}%]"
        lines.append(
            f"{name:<22} {main_str:<26} {group_str:<16} {data['heap_live_mb']:<10.2f} "
            f"{cpu_str:<22} {data['keyable_panel_instances']:<6} {data['errors']:<4}"
        )
    return "\n".join(lines)


def check_budgets(phases: dict[str, dict[str, Any]], args: argparse.Namespace) -> list[str]:
    failures: list[str] = []
    checks = [
        ("hidden_idle", args.max_idle_mb),
        ("window_open", args.max_open_mb),
        ("post_close_reclaimed", args.max_reclaimed_mb),
    ]
    for phase_name, ceiling in checks:
        if ceiling is None or phase_name not in phases:
            continue
        actual = phases[phase_name]["main_footprint_mb"]["median"]
        if actual > ceiling:
            failures.append(
                f"{phase_name} median main footprint {actual:.2f} MB exceeded budget {ceiling:.2f} MB"
            )
    for phase_name, data in phases.items():
        if data["errors"] > 0:
            failures.append(f"{phase_name} recorded {data['errors']} trial errors")
    return failures


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trials", type=int, default=5, help="Trials per phase (default: 5)")
    parser.add_argument(
        "--mode",
        choices=["all", "idle", "open", "reclaimed"],
        default="all",
        help="Which UI operating state(s) to measure (default: all)",
    )
    parser.add_argument(
        "--relaunch",
        action="store_true",
        help="Restart /Applications/Light Stats.app cleanly before measuring",
    )
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON")
    parser.add_argument("--max-idle-mb", type=float, default=None)
    parser.add_argument("--max-open-mb", type=float, default=None)
    parser.add_argument("--max-reclaimed-mb", type=float, default=None)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.trials < 1:
        print("--trials must be >= 1", file=sys.stderr)
        return 2

    if args.relaunch:
        relaunch_app()

    host = host_context()
    main_pid, _, _ = find_processes()
    phases: dict[str, dict[str, Any]] = {}

    if args.mode in ("all", "idle"):
        phases["hidden_idle"] = measure_phase("hidden_idle", args.trials)

    if args.mode in ("all", "open", "reclaimed"):
        open_popover_and_verify(main_pid)
        if args.mode in ("all", "open"):
            phases["window_open"] = measure_phase("window_open", args.trials)
        close_popover_and_verify(main_pid)
        if args.mode in ("all", "reclaimed"):
            phases["post_close_reclaimed"] = measure_phase("post_close_reclaimed", args.trials)

    failures = check_budgets(phases, args)
    payload = {
        "host": host,
        "phases": phases,
        "budget_failures": failures,
    }
    if args.json:
        print(json.dumps(payload, indent=2))
    else:
        print(format_table(phases, host))
        if failures:
            print("\nFAILURES:", file=sys.stderr)
            for item in failures:
                print(f"  - {item}", file=sys.stderr)

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
