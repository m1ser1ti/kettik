#!/usr/bin/env python3
"""Сводит журнал замеров Kettik в таблицу Markdown.

    python3 scripts/bench_report.py                 все серии
    python3 scripts/bench_report.py base/           только серии, метка которых начинается с «base/»
    python3 scripts/bench_report.py base/ --latest  по одной, самой свежей, серии на каждую метку
    python3 scripts/bench_report.py ab/ --merge     сложить все серии с одинаковой меткой

Журнал пишет команда «kettik bench»: по одной строке JSON на серию прогонов в
~/Library/Application Support/Kettik/benchmarks/results.jsonl (или в $KETTIK_HOME/benchmarks/).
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
        print(f"Журнал замеров не найден: {path}", file=sys.stderr)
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
        # Серии с одной меткой складываются: так сводятся чередующиеся прогоны сравнения А/Б.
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
        print("Нет серий с такой меткой.", file=sys.stderr)
        return 1

    print("| Метка | Сборка | Прогонов | FPS | 1 % худших | Кадр p99, мс | Работа, мс | Вывод, мс | "
          "Разброс, % | Ядер | Память, МБ | Видеоядро, % | Нагрев |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    order = {"nominal": 0, "fair": 1, "serious": 2, "critical": 3}
    for record in records:
        runs = record.get("runs", [])
        usage = record.get("usage", [])
        fps = stat(runs, "avg_fps")
        work = stat(runs, "work_ms_avg")
        # Разброс считается по FPS: у сцен, упирающихся в видеоядро, работа на кадр близка к нулю,
        # и её относительный разброс ни о чём не говорит.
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
                  failed=f" (+{failed} сбой)" if failed else "",
                  fps=cell(fps), low=cell(stat(runs, "low1_fps")), p99=cell(stat(runs, "frame_ms_p99"), 2),
                  work=cell(work, 2), present=cell(stat(runs, "present_ms_avg"), 2), spread=spread,
                  cores="—" if cores is None else f"{cores:.2f}", memory=memory,
                  gpu="—" if gpu is None else f"{gpu:.0f}", thermal=thermal))
    return 0


if __name__ == "__main__":
    sys.exit(main())
