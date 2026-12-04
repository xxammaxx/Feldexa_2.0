import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from recognition_optimizer.benchmark.runs import (  # noqa: E402
    InputError, load_field_ground_truth, load_prediction_run,
)
from _fixtures import (  # noqa: E402
    SHA_DEV, field, rect, suggestion, write_field_gt, write_run, write_t403_run,
)


class PredictionRunTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_corpus_form_shape_with_runtime_and_memory(self):
        path = write_run(
            self.root / "form.json", form_id="a", family="devfam",
            split="development", source_sha=SHA_DEV,
            suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12), label="Miete")],
            ocr_lines=[{"text": "Miete", "rect": rect(10, 10, 40, 12),
                        "confidence": 0.9}],
            timing={"importMs": 1.5, "analysisMs": 2.0, "totalMs": 3.5},
            memory={"before": {"residentBytes": 10}, "after": {"peakResidentBytes": 20}})
        run = load_prediction_run(path)
        self.assertEqual(run.form_id, "a")
        self.assertEqual(run.family, "devfam")
        self.assertEqual(run.split, "development")
        self.assertEqual(run.source_sha256, SHA_DEV)
        self.assertEqual(run.predictions[0].label_text, "Miete")
        self.assertEqual(run.ocr_page_index, 0)
        self.assertEqual(run.timing.total_ms, 3.5)
        self.assertEqual(run.memory.after_peak_bytes, 20)

    def test_t403_shape(self):
        path = write_t403_run(self.root / "t403.json", suite_id="wohngeld-mz-2023",
                              fixture_sha="f" * 64,
                              suggestions=[suggestion("s1", 0, rect(1, 1, 10, 10))])
        run = load_prediction_run(path)
        self.assertEqual(run.suite_id, "wohngeld-mz-2023")
        self.assertEqual(run.source_sha256, "f" * 64)
        self.assertIsNone(run.form_id)

    def test_flat_shape(self):
        path = self.root / "flat.json"
        path.write_text(json.dumps({"suggestions": [
            suggestion("p1", 0, rect(1, 1, 10, 10), label="A")]}), encoding="utf-8")
        run = load_prediction_run(path)
        self.assertEqual(len(run.predictions), 1)

    def test_malformed_predictions_fail_closed(self):
        path = self.root / "duplicate.json"
        path.write_text(json.dumps({"suggestions": [
            suggestion("p1", 0, rect(1, 1, 10, 10)),
            suggestion("p1", 0, rect(5, 5, 10, 10))]}), encoding="utf-8")
        with self.assertRaises(InputError):
            load_prediction_run(path)
        bad_label = self.root / "bad-label.json"
        bad_label.write_text(json.dumps({"suggestions": [
            {"id": "p1", "pageIndex": 0, "rect": rect(1, 1, 10, 10),
             "labelText": 5}]}), encoding="utf-8")
        with self.assertRaises(InputError):
            load_prediction_run(bad_label)
        no_suggestions = self.root / "empty.json"
        no_suggestions.write_text("{}", encoding="utf-8")
        with self.assertRaises(InputError):
            load_prediction_run(no_suggestions)

    def test_missing_file_is_reported(self):
        with self.assertRaises(InputError):
            load_prediction_run(self.root / "absent.json")


class GroundTruthTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_field_gt_v1_parses_text_lines_and_optional_null_label(self):
        path = write_field_gt(
            self.root / "gt.json", suite_id="s", family="f", split="development",
            source_sha=SHA_DEV,
            fields=[field("f1", 0, rect(10, 10, 100, 12), label="Miete"),
                    field("f2", 0, rect(10, 40, 100, 12), label=None,
                          label_required=True)],
            text_lines=[{"pageIndex": 0, "rect": rect(10, 10, 100, 12),
                         "text": "Miete 500"}])
        truth = load_field_ground_truth(path)
        self.assertEqual(truth.document.split, "development")
        self.assertEqual(len(truth.gt_fields), 2)
        self.assertIsNone(truth.gt_fields[1].label)
        self.assertEqual(truth.text_lines[0].text, "Miete 500")
        self.assertEqual(truth.provenance_kind, "synthetic")

    def test_gt_with_embedded_product_output_is_rejected(self):
        path = self.root / "bad.json"
        payload = {"schemaVersion": 1, "suiteId": "s", "suggestions": [],
                   "document": {"family": "f", "split": "development",
                                "sourceSha256": SHA_DEV},
                   "provenance": {"kind": "synthetic"}, "pages": [], "fields": []}
        path.write_text(json.dumps(payload), encoding="utf-8")
        with self.assertRaises(InputError):
            load_field_ground_truth(path)

    def test_gt_rejects_unknown_type_and_rejected_verification(self):
        path = write_field_gt(self.root / "gt.json", suite_id="s", family="f",
                              split="development", source_sha=SHA_DEV,
                              fields=[field("f1", 0, rect(1, 1, 10, 10),
                                            field_type="mystery")])
        with self.assertRaises(InputError):
            load_field_ground_truth(path)
        bad = json.loads(path.read_text())
        bad["fields"][0]["type"] = "text"
        bad["fields"][0]["verification"]["state"] = "rejected"
        path.write_text(json.dumps(bad), encoding="utf-8")
        with self.assertRaises(InputError):
            load_field_ground_truth(path)

    def test_corpus_gt_label_verification_none_drops_label(self):
        path = self.root / "corpus.json"
        payload = {
            "kind": "fex-de-field-ground-truth", "schemaVersion": "1.1.0",
            "form": {"id": "f", "family": "f", "split": "development",
                     "sha256": SHA_DEV},
            "pages": [{"index": 0, "widthPt": 600, "heightPt": 800}],
            "fields": [
                {"id": "f1", "pageIndex": 0,
                 "rect": {"xPt": 1, "yPt": 1, "widthPt": 10, "heightPt": 10},
                 "type": "radio", "label": "ja", "labelRequired": True,
                 "labelVerification": "text-confirmed",
                 "verification": "widget-rect+vector-confirmed"},
                {"id": "f2", "pageIndex": 0,
                 "rect": {"xPt": 20, "yPt": 1, "widthPt": 10, "heightPt": 10},
                 "type": "text", "label": "Kommentar", "labelRequired": True,
                 "labelVerification": "none",
                 "verification": "widget-rect+vector-confirmed"},
            ],
        }
        path.write_text(json.dumps(payload), encoding="utf-8")
        truth = load_field_ground_truth(path)
        self.assertEqual(truth.gt_fields[0].field_type, "checkbox")
        self.assertEqual(truth.gt_fields[0].label, "ja")
        self.assertIsNone(truth.gt_fields[1].label)
        self.assertEqual(truth.source_shape, "corpus-gt-1.1.0")


if __name__ == "__main__":
    unittest.main()
