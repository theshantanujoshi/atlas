"""Regression checks for the saved benchmark evidence summarizer."""

import csv
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "tools" / "summarize-benchmark.py"
SPEC = importlib.util.spec_from_file_location("summarize_benchmark", SOURCE)
MODULE = importlib.util.module_from_spec(SPEC)
sys.dont_write_bytecode = True
SPEC.loader.exec_module(MODULE)


class BenchmarkIntegrityTests(unittest.TestCase):
    def test_rejects_missing_first_output(self):
        original = ROOT / "docs" / "results" / "benchmark-samples.csv"
        with original.open(newline="", encoding="utf-8-sig") as source:
            reader = csv.DictReader(source)
            fields = reader.fieldnames
            rows = list(reader)
        target = next(row for row in rows if row["workload"] == "startup")
        target["guest_first_output_ms"] = "-1"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "missing-output.csv"
            with path.open("w", newline="", encoding="utf-8") as output:
                writer = csv.DictWriter(output, fieldnames=fields)
                writer.writeheader()
                writer.writerows(rows)
            with self.assertRaisesRegex(ValueError, "guest_first_output_ms"):
                MODULE.analyze(path)

    def test_rejects_conflicting_batch_wall_time(self):
        original = ROOT / "docs" / "results" / "benchmark-samples.csv"
        with original.open(newline="", encoding="utf-8-sig") as source:
            reader = csv.DictReader(source)
            fields = reader.fieldnames
            rows = list(reader)
        target = [row for row in rows if row["workload"] == "cpu" and
                  row["vm_count"] == "8" and row["sample_index"] == "0" and
                  row["worker_index"] == "1"]
        self.assertEqual(len(target), 1)
        target[0]["batch_wall_ms"] = "999999"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "inconsistent.csv"
            with path.open("w", newline="", encoding="utf-8") as output:
                writer = csv.DictWriter(output, fieldnames=fields)
                writer.writeheader()
                writer.writerows(rows)
            with self.assertRaisesRegex(ValueError, "Inconsistent batch_wall_ms"):
                MODULE.analyze(path)


if __name__ == "__main__":
    unittest.main()
