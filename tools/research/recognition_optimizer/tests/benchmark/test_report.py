import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from recognition_optimizer.benchmark.registry import build_registry, load_run_index  # noqa: E402
from recognition_optimizer.benchmark.report import (  # noqa: E402
    build_report, compare_reference, load_frozen_baseline, render_markdown,
    write_report,
)
from recognition_optimizer.benchmark.variants import BenchmarkRunner  # noqa: E402
from _fixtures import (  # noqa: E402
    SHA_DEV, field, rect, suggestion, write_field_gt, write_manifest, write_run,
    write_run_index,
)


def build_case(root: Path):
    gt_root = root / "gt"
    write_field_gt(gt_root / "development/a.json", suite_id="a", family="devfam",
                   split="development", source_sha=SHA_DEV,
                   fields=[field("f1", 0, rect(10, 10, 100, 12), label="Miete"),
                           field("f2", 0, rect(10, 40, 100, 12), label="Betrag")])
    write_manifest(root / "manifest.json", [
        {"id": "a", "family": "devfam", "split": "development",
         "path": "development/a.json", "sha256": SHA_DEV}])
    write_run(root / "runs/a.json", form_id="a", family="devfam",
              split="development", source_sha=SHA_DEV,
              suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12), label="Miete"),
                           suggestion("p2", 0, rect(10, 40, 100, 12), label="Betrag")])
    write_run_index(root / "runs/index.json", {
        "a": {"A": {"path": "a.json", "sourceSha256": SHA_DEV,
                    "evidenceClass": "EMULATOR"}}})
    registry = build_registry(root / "manifest.json", gt_root)
    index = load_run_index(root / "runs/index.json", registry)
    outcome = BenchmarkRunner(registry, gt_root, index).run(("A", "B", "C", "D"))
    return registry, outcome


class ReportTest(unittest.TestCase):
    def test_report_json_is_deterministic_and_path_free(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            registry, outcome = build_case(root)
            baseline = load_frozen_baseline()
            first = build_report(registry=registry, outcome=outcome,
                                 frozen_baseline=baseline)
            second = build_report(registry=registry, outcome=outcome,
                                  frozen_baseline=baseline)
            first_text = json.dumps(first, indent=1, sort_keys=True, ensure_ascii=False)
            second_text = json.dumps(second, indent=1, sort_keys=True, ensure_ascii=False)
            self.assertEqual(first_text, second_text)
            self.assertNotIn("/home/", first_text)
            self.assertNotIn("generatedAt", first_text)
            output_json = root / "report.json"
            output_md = root / "report.md"
            write_report(first, output_json, output_md)
            first_bytes = output_json.read_bytes()
            write_report(second, output_json, output_md)
            self.assertEqual(first_bytes, output_json.read_bytes())
            markdown = output_md.read_text(encoding="utf-8")
            for heading in ("## Dataset registry", "## Frozen baseline",
                            "## Variant status", "## What can and cannot be compared"):
                self.assertIn(heading, markdown)
            self.assertNotIn("/home/", markdown)

    def test_reference_comparison_matches_then_detects_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            registry, outcome = build_case(root)
            baseline = load_frozen_baseline()
            report = build_report(registry=registry, outcome=outcome,
                                  frozen_baseline=baseline)
            metrics = report["variants"]["A"]["forms"][0]["metrics"]
            reference = json.loads(json.dumps({
                "matching": {"matchedPairs": metrics["matching"]["matchedPairs"],
                             "unmatchedGt": metrics["matching"]["unmatchedGt"]},
                "labels": metrics["labels"],
                "counts": {"fullyCorrect": metrics["counts"]["fullyCorrect"]},
                "detection": {"typeAgnostic": metrics["detection"]["typeAgnostic"]},
                "types": {"accuracy": metrics["types"]["accuracy"]},
            }))
            path = root / "reference.json"
            path.write_text(json.dumps(reference), encoding="utf-8")
            compared = compare_reference(report["variants"], path, "a")
            self.assertEqual(compared["status"], "MATCH")
            reference["labels"]["accuracy"]["numerator"] -= 1
            path.write_text(json.dumps(reference), encoding="utf-8")
            compared = compare_reference(report["variants"], path, "a")
            self.assertEqual(compared["status"], "MISMATCH")

    def test_frozen_baseline_contract(self):
        baseline = load_frozen_baseline()
        self.assertEqual(baseline["run"]["suggestions"], 337)
        self.assertEqual(baseline["run"]["matched"], 185)
        self.assertEqual(baseline["run"]["mismatched"], 104)
        self.assertAlmostEqual(baseline["run"]["labelAccuracy"], 0.6401384083044983)
        self.assertAlmostEqual(baseline["run"]["labelCoverage"], 0.857566765578635)

    def test_markdown_rate_formatting(self):
        with tempfile.TemporaryDirectory() as directory:
            registry, outcome = build_case(Path(directory))
            report = build_report(registry=registry, outcome=outcome,
                                  frozen_baseline=load_frozen_baseline())
            markdown = render_markdown(report)
            self.assertIn("1.0000 (2/2)", markdown)
            self.assertIn("NOT_RUN", markdown)


if __name__ == "__main__":
    unittest.main()
