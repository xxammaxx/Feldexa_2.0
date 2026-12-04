import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from recognition_optimizer.benchmark.cli import main  # noqa: E402
from _fixtures import (  # noqa: E402
    SHA_DEV, field, rect, suggestion, write_field_gt, write_manifest, write_run,
    write_run_index,
)


class CliTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        gt_root = self.root / "gt"
        write_field_gt(gt_root / "development/a.json", suite_id="a",
                       family="devfam", split="development", source_sha=SHA_DEV,
                       fields=[field("f1", 0, rect(10, 10, 100, 12), label="Miete")])
        write_manifest(self.root / "manifest.json", [
            {"id": "a", "family": "devfam", "split": "development",
             "path": "development/a.json", "sha256": SHA_DEV}])
        write_run(self.root / "runs/a.json", form_id="a", family="devfam",
                  split="development", source_sha=SHA_DEV,
                  suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12), label="Miete")])
        write_run_index(self.root / "runs/index.json", {
            "a": {"A": {"path": "a.json", "sourceSha256": SHA_DEV}}})
        self.arguments = [
            "--gt-manifest", str(self.root / "manifest.json"),
            "--gt-root", str(gt_root),
            "--run-index", str(self.root / "runs/index.json"),
            "--out-json", str(self.root / "report.json"),
            "--out-md", str(self.root / "report.md"),
        ]

    def test_cli_writes_byte_identical_reports(self):
        self.assertEqual(main(self.arguments), 0)
        first = (self.root / "report.json").read_bytes()
        self.assertEqual(main(self.arguments), 0)
        self.assertEqual(first, (self.root / "report.json").read_bytes())
        self.assertTrue((self.root / "report.md").exists())

    def test_cli_fails_closed_on_missing_manifest(self):
        arguments = list(self.arguments)
        arguments[1] = str(self.root / "absent.json")
        self.assertEqual(main(arguments), 2)
        self.assertFalse((self.root / "report.json").exists())

    def test_cli_variant_selection(self):
        arguments = self.arguments + ["--variant", "A"]
        self.assertEqual(main(arguments), 0)
        report = (self.root / "report.json").read_text(encoding="utf-8")
        import json
        payload = json.loads(report)
        self.assertEqual(list(payload["variants"]), ["A"])


if __name__ == "__main__":
    unittest.main()
