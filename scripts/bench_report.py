#!/usr/bin/env python3
"""Turns the Kettik benchmark journal into a Markdown table.

    python3 scripts/bench_report.py                 all series
    python3 scripts/bench_report.py base/           only series whose label starts with "base/"
    python3 scripts/bench_report.py base/ --latest  one, the newest, series per label
    python3 scripts/bench_report.py ab/ --merge     merge all series with the same label

The journal is written by "kettik bench": one JSON line per series of runs in
~/Library/Application Support/Kettik/benchmarks/results.jsonl (or in $KETTIK_HOME/benchmarks/).
"""
import json
import os
import sys
from pathlib import Path


def journal_path() -> Path:
    home = os.environ.get("KETTIK_HOME") or str(Path.home() / "Library/Application Support/Kettik")
    return Path(home) / "benchmarks" / "results.jsonl"


def stat(runs, key):
    values = []
    for run in runs:
        try:
            values.append(float(run[key]))
        except (KeyError, ValueError):
            pass
    if not values:
        return None
    mean = sum(values) / len(values)
    spread = (max(values) - min(values)) / abs(mean) * 100 if mean else 0.0
    return mean, spread


def cell(value, digits=1):
    return "—" if value is None else f"{value[0]:.{digits}f}"


def average(items, key):
    values = [item[key] for item in items if item.get(key, -1) is not None and item.get(key, -1) >= 0]
    return sum(values) / len(values) if values else None


def main() -> int:
    arguments = [a for a in sys.argv[1:] if not a.startswith("--")]
    prefix = arguments[0] if arguments else ""
    latest_only = "--latest" in sys.argv
    path = journal_path()
    if not path.exists():
        print(f"Benchmark journal not found: {path}", file=sys.stderr)
        return 1

    records = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        record = json.loads(line)
        if record.get("label", "").startswith(prefix):
            records.append(record)
    if latest_only:
        newest = {}
        for record in records:
            newest[record.get("label", "")] = record
        records = list(newest.values())
    if "--merge" in sys.argv:
        # Series with the same label are merged: this combines interleaved A/B comparison runs.
        merged = {}
        for record in records:
            label = record.get("label", "")
            if label in merged:
                merged[label]["runs"] = merged[label]["runs"] + record.get("runs", [])
                merged[label]["usage"] = merged[label]["usage"] + record.get("usage", [])
                merged[label]["failedRuns"] = merged[label].get("failedRuns", 0) + record.get("failedRuns", 0)
            else:
                merged[label] = dict(record)
        records = list(merged.values())
    if not records:
        print("No series with this label.", file=sys.stderr)
        return 1

    print("| Label | Build | Runs | FPS | 1% low | Frame p99, ms | Work, ms | Present, ms | "
          "Spread, % | Cores | Memory, MB | GPU, % | Heat |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    order = {"nominal": 0, "fair": 1, "serious": 2, "critical": 3}
    for record in records:
        runs = record.get("runs", [])
        usage = record.get("usage", [])
        fps = stat(runs, "avg_fps")
        work = stat(runs, "work_ms_avg")
        # Spread is computed on FPS: in GPU-bound scenes the work per frame is close to zero,
        # and its relative spread says nothing.
        spread = fps[1] if fps else 0.0
        cores = average(usage, "cpuCores")
        gpu = average(usage, "gpuAveragePercent")
        memory = max((u.get("memoryPeakMB", 0) for u in usage), default=0)
        thermal = max((u.get("thermalWorst", "nominal") for u in usage), key=lambda t: order.get(t, 0),
                      default="nominal")
        failed = record.get("failedRuns", 0)
        print("| {label} | {runtime}, {graphics} | {count}{failed} | {fps} | {low} | {p99} | {work} | {present} | "
              "{spread:.1f} | {cores} | {memory:.0f} | {gpu} | {thermal} |".format(
                  label=record.get("label") or "—", runtime=record.get("runtime", "?"),
                  graphics=record.get("graphics", "?"), count=len(runs),
                  failed=f" (+{failed} failed)" if failed else "",
                  fps=cell(fps), low=cell(stat(runs, "low1_fps")), p99=cell(stat(runs, "frame_ms_p99"), 2),
                  work=cell(work, 2), present=cell(stat(runs, "present_ms_avg"), 2), spread=spread,
                  cores="—" if cores is None else f"{cores:.2f}", memory=memory,
                  gpu="—" if gpu is None else f"{gpu:.0f}", thermal=thermal))
    return 0


if __name__ == "__main__":
    sys.exit(main())
