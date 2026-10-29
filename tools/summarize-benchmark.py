"""Validate benchmark samples and emit reproducible median/p95 summaries."""

import csv
import hashlib
import json
import math
import statistics
import sys
from collections import defaultdict
from pathlib import Path


def summary(values):
    ordered = sorted(values)
    return {"median": statistics.median(ordered),
            "p95": ordered[math.ceil(0.95 * len(ordered)) - 1]}


def analyze(path):
    raw = path.read_bytes()
    rows = list(csv.DictReader(raw.decode("utf-8-sig").splitlines()))
    required = ("workload", "vm_count", "sample_index", "worker_index", "seed",
                "iterations", "guest_checksum", "native_checksum", "guest_setup_ms",
                "guest_first_output_ms", "guest_useful_ms", "guest_execution_ms",
                "guest_teardown_ms", "worker_process_start_ms", "worker_control_ms",
                "guest_commit_bytes", "worker_private_bytes", "worker_working_set_bytes",
                "worker_handles", "supervisor_private_bytes", "supervisor_handles",
                "native_ms", "console_bytes", "batch_wall_ms", "overlap_confirmed",
                "worker_shutdown_ms", "batch_shutdown_ms")
    if not rows or set(rows[0]) != set(required):
        raise ValueError("Benchmark CSV schema differs from the required fields")
    grouped = defaultdict(lambda: defaultdict(dict))
    for row in rows:
        workload = row["workload"]
        count = int(row["vm_count"])
        sample = int(row["sample_index"])
        worker = int(row["worker_index"])
        if workload not in ("cpu", "startup", "console") or count not in (1, 2, 4, 8) or \
                (workload == "console" and count != 1) or sample < 0 or worker < 0 or worker >= count:
            raise ValueError("Invalid workload or sample index")
        slot = grouped[(workload, count)][sample]
        if worker in slot:
            raise ValueError("Duplicate worker sample")
        for field in required[8:]:
            if field == "overlap_confirmed":
                continue
            value = float(row[field])
            if not math.isfinite(value) or (field != "guest_first_output_ms" and value < 0):
                raise ValueError(f"Invalid numeric measurement: {field}")
        if int(row["guest_commit_bytes"]) != 1048576 or int(row["worker_private_bytes"]) <= 0:
            raise ValueError("Missing committed RAM or worker memory")
        if workload == "cpu" and (int(row["iterations"]) != 100000000 or
                                  row["guest_checksum"] != row["native_checksum"] or
                                  float(row["native_ms"]) <= 0 or float(row["guest_useful_ms"]) <= 0 or
                                  row["overlap_confirmed"] != "1" or
                                  int(row["console_bytes"]) != 2):
            raise ValueError("CPU workload failed checksum or timing validation")
        if workload == "console" and int(row["console_bytes"]) != 4096:
            raise ValueError("Console output byte count differs from fixture")
        if workload == "startup" and (float(row["worker_process_start_ms"]) <= 0 or
                                      float(row["guest_setup_ms"]) <= 0 or
                                      float(row["worker_shutdown_ms"]) <= 0 or
                                      float(row["batch_shutdown_ms"]) <= 0):
            raise ValueError("Cold-start timing is missing")
        slot[worker] = row

    expected_groups = {(kind, count) for kind in ("cpu", "startup") for count in (1, 2, 4, 8)} | \
                      {("console", 1)}
    if set(grouped) != expected_groups:
        raise ValueError("A benchmark configuration is missing")
    result = {"csv_sha256": hashlib.sha256(raw).hexdigest(), "row_count": len(rows), "groups": {}}
    sample_counts = set()
    for (workload, count), samples in sorted(grouped.items()):
        sample_counts.add(len(samples))
        if set(samples) != set(range(len(samples))) or any(set(workers) != set(range(count)) for workers in samples.values()):
            raise ValueError("A benchmark sample is incomplete")
        for workers in samples.values():
            shared_fields = ["batch_wall_ms"]
            if workload == "startup":
                shared_fields.append("batch_shutdown_ms")
            for field in shared_fields:
                values = [float(workers[index][field]) for index in range(count)]
                if any(value != values[0] for value in values[1:]):
                    raise ValueError(f"Inconsistent {field} across worker rows")
        entries = [samples[s][w] for s in sorted(samples) for w in range(count)]
        fields = ["guest_setup_ms", "guest_first_output_ms", "guest_execution_ms",
                  "guest_teardown_ms", "worker_control_ms", "worker_private_bytes",
                  "worker_working_set_bytes", "worker_handles"]
        if workload == "cpu":
            fields += ["guest_useful_ms", "native_ms"]
        if workload == "startup":
            fields += ["worker_process_start_ms", "worker_shutdown_ms"]
        stats = {field: summary([float(row[field]) for row in entries]) for field in fields}
        batch = [samples[s][0] for s in sorted(samples)]
        stats["batch_wall_ms"] = summary([float(row["batch_wall_ms"]) for row in batch])
        if workload == "startup":
            stats["batch_shutdown_ms"] = summary([float(row["batch_shutdown_ms"]) for row in batch])
        stats["aggregate_worker_private_bytes"] = summary([
            sum(int(row["worker_private_bytes"]) for row in workers.values()) for workers in samples.values()])
        stats["supervisor_private_bytes"] = summary([float(row["supervisor_private_bytes"]) for row in batch])
        if workload == "cpu":
            stats["guest_to_native_useful_ratio"] = summary([
                float(row["guest_useful_ms"]) / float(row["native_ms"]) for row in entries])
        if workload == "console":
            stats["console_bytes_per_second"] = summary([
                4096 * 1000 / float(row["guest_execution_ms"]) for row in entries])
        result["groups"][f"{workload}_{count}"] = {"samples": len(samples), "rows": len(entries),
                                                    "guest_commit_bytes": count * 1048576,
                                                    "metrics": stats}
    if len(sample_counts) != 1 or next(iter(sample_counts)) < 30 or len(rows) != 31 * next(iter(sample_counts)):
        raise ValueError("Expected at least 30 complete samples in every configuration")
    result["samples_per_configuration"] = next(iter(sample_counts))
    return result


if __name__ == "__main__":
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("docs/results/benchmark-samples.csv")
    print(json.dumps(analyze(source), indent=2))
