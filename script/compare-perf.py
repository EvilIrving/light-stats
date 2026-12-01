#!/usr/bin/env python3
"""Compare two Light Stats performance recording JSONL files or directories.

Reads `performance-v1-*.jsonl` records produced by `PerformanceLogService`
(`action == "sampled"`) and reports mean / p95 / max deltas across CPU,
physical memory footprint, thread count, and wakeup rates.

Usage:
    python3 script/compare-perf.py <baseline_path> <candidate_path>
    python3 script/compare-perf.py --json <baseline_path> <candidate_path>
"""

from __future__ import annotations

import argparse
from datetime import datetime
import glob
import json
import math
import os
import statistics
import sys
from typing import Any


def resolve_jsonl_files(path: str) -> list[str]:
    if os.path.isdir(path):
        files = sorted(glob.glob(os.path.join(path, "performance-v1-*.jsonl")))
        if not files:
            files = sorted(glob.glob(os.path.join(path, "*.jsonl")))
        return files
    if os.path.isfile(path):
        return [path]
    raise FileNotFoundError(f"Path not found: {path}")


def extract_field_value(fields: dict[str, Any], key: str) -> Any:
    raw = fields.get(key)
    if isinstance(raw, dict) and "value" in raw:
        return raw["value"]
    return raw


def parse_iso_timestamp(value: str) -> float:
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def load_samples(path: str, session_filter: str | None) -> list[dict[str, Any]]:
    samples: list[dict[str, Any]] = []
    for file_path in resolve_jsonl_files(path):
        with open(file_path, "r", encoding="utf-8") as handle:
            for line in handle:
                text = line.strip()
                if not text:
                    continue
                record = json.loads(text)
                if record.get("action") != "sampled":
                    continue
                if session_filter and record.get("sessionID") != session_filter:
                    continue
                samples.append(record)
    samples.sort(key=lambda item: parse_iso_timestamp(item["timestamp"]))
    return samples


def percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = max(0, min(len(ordered) - 1, math.ceil(fraction * len(ordered)) - 1))
    return ordered[index]


def compute_counter_rate_per_min(samples: list[dict[str, Any]], key: str) -> float | None:
    grouped: dict[str, list[tuple[float, float]]] = {}
    for record in samples:
        value = extract_field_value(record.get("fields", {}), key)
        if not isinstance(value, (int, float)):
            continue
        session_id = str(record.get("sessionID", "default"))
        ts = parse_iso_timestamp(record["timestamp"])
        grouped.setdefault(session_id, []).append((ts, float(value)))

    total_delta = 0.0
    total_minutes = 0.0
    for points in grouped.values():
        points.sort(key=lambda item: item[0])
        for (t0, v0), (t1, v1) in zip(points, points[1:]):
            dt = (t1 - t0) / 60.0
            dv = v1 - v0
            if dt > 0 and dv >= 0:
                total_delta += dv
                total_minutes += dt
    if total_minutes <= 0:
        return None
    return total_delta / total_minutes


def summarize(samples: list[dict[str, Any]]) -> dict[str, Any]:
    def numbers(key: str, scale: float = 1.0) -> list[float]:
        result: list[float] = []
        for record in samples:
            val = extract_field_value(record.get("fields", {}), key)
            if isinstance(val, (int, float)):
                result.append(float(val) * scale)
        return result

    mb = 1.0 / (1024.0 * 1024.0)
    cpu = numbers("app.cpu.percent")
    footprint_mb = numbers("app.memory.physicalFootprintBytes", mb)
    peak_mb = numbers("app.memory.peakPhysicalFootprintBytes", mb)
    threads = numbers("app.threadCount")

    def stats(vals: list[float]) -> dict[str, float | None]:
        if not vals:
            return {"mean": None, "p95": None, "max": None}
        return {
            "mean": statistics.fmean(vals),
            "p95": percentile(vals, 0.95),
            "max": max(vals),
        }

    return {
        "sampleCount": len(samples),
        "cpuPercent": stats(cpu),
        "physicalFootprintMB": stats(footprint_mb),
        "peakFootprintMB": stats(peak_mb),
        "threadCount": stats(threads),
        "idleWakeupsPerMin": compute_counter_rate_per_min(samples, "app.wakeups.idle"),
        "interruptWakeupsPerMin": compute_counter_rate_per_min(samples, "app.wakeups.interrupt"),
    }


def format_num(value: float | None, unit: str = "") -> str:
    if value is None:
        return "n/a"
    return f"{value:.2f}{unit}"


def format_delta(before: float | None, after: float | None, unit: str = "") -> str:
    if before is None or after is None:
        return "n/a"
    diff = after - before
    sign = "+" if diff > 0 else ""
    if abs(before) > 1e-9:
        pct = (diff / before) * 100.0
        return f"{sign}{diff:.2f}{unit} ({sign}{pct:.1f}%)"
    return f"{sign}{diff:.2f}{unit}"


def render_markdown(base: dict[str, Any], cand: dict[str, Any]) -> str:
    rows = [
        ("Samples", str(base["sampleCount"]), str(cand["sampleCount"]), ""),
        (
            "App CPU (mean)",
            format_num(base["cpuPercent"]["mean"], "%"),
            format_num(cand["cpuPercent"]["mean"], "%"),
            format_delta(base["cpuPercent"]["mean"], cand["cpuPercent"]["mean"], "%"),
        ),
        (
            "App CPU (p95)",
            format_num(base["cpuPercent"]["p95"], "%"),
            format_num(cand["cpuPercent"]["p95"], "%"),
            format_delta(base["cpuPercent"]["p95"], cand["cpuPercent"]["p95"], "%"),
        ),
        (
            "Physical Footprint (mean)",
            format_num(base["physicalFootprintMB"]["mean"], " MB"),
            format_num(cand["physicalFootprintMB"]["mean"], " MB"),
            format_delta(base["physicalFootprintMB"]["mean"], cand["physicalFootprintMB"]["mean"], " MB"),
        ),
        (
            "Physical Footprint (max)",
            format_num(base["physicalFootprintMB"]["max"], " MB"),
            format_num(cand["physicalFootprintMB"]["max"], " MB"),
            format_delta(base["physicalFootprintMB"]["max"], cand["physicalFootprintMB"]["max"], " MB"),
        ),
        (
            "Peak Footprint (max)",
            format_num(base["peakFootprintMB"]["max"], " MB"),
            format_num(cand["peakFootprintMB"]["max"], " MB"),
            format_delta(base["peakFootprintMB"]["max"], cand["peakFootprintMB"]["max"], " MB"),
        ),
        (
            "Threads (mean)",
            format_num(base["threadCount"]["mean"]),
            format_num(cand["threadCount"]["mean"]),
            format_delta(base["threadCount"]["mean"], cand["threadCount"]["mean"]),
        ),
        (
            "Idle Wakeups / min",
            format_num(base["idleWakeupsPerMin"]),
            format_num(cand["idleWakeupsPerMin"]),
            format_delta(base["idleWakeupsPerMin"], cand["idleWakeupsPerMin"]),
        ),
        (
            "Interrupt Wakeups / min",
            format_num(base["interruptWakeupsPerMin"]),
            format_num(cand["interruptWakeupsPerMin"]),
            format_delta(base["interruptWakeupsPerMin"], cand["interruptWakeupsPerMin"]),
        ),
    ]
    lines = [
        "| Metric | Baseline | Candidate | Delta |",
        "| --- | ---: | ---: | ---: |",
    ]
    for metric, before, after, delta in rows:
        lines.append(f"| {metric} | {before} | {after} | {delta} |")
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Compare Light Stats performance JSONL recordings.")
    parser.add_argument("baseline", help="Baseline JSONL file or recordings directory")
    parser.add_argument("candidate", help="Candidate JSONL file or recordings directory")
    parser.add_argument("--baseline-session", help="Optional sessionID filter for baseline")
    parser.add_argument("--candidate-session", help="Optional sessionID filter for candidate")
    parser.add_argument("--json", action="store_true", help="Output structured JSON instead of Markdown")
    args = parser.parse_args(argv)

    base_samples = load_samples(args.baseline, args.baseline_session)
    cand_samples = load_samples(args.candidate, args.candidate_session)
    if not base_samples or not cand_samples:
        print("Error: both baseline and candidate must contain at least one 'sampled' record.", file=sys.stderr)
        return 1

    base_summary = summarize(base_samples)
    cand_summary = summarize(cand_samples)
    if args.json:
        print(json.dumps({"baseline": base_summary, "candidate": cand_summary}, indent=2, sort_keys=True))
    else:
        print(render_markdown(base_summary, cand_summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
