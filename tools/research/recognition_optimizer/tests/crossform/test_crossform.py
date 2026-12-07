"""Tests for the cross-form evaluation harness."""
from __future__ import annotations

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

from recognition_optimizer.crossform import (
    build_baseline, compare_evaluation, discover_predictions, evaluate,
    load_dataset, validate_against_reference,
)
from recognition_optimizer.crossform.dataset import CrossformError
from recognition_optimizer.crossform.evaluate import fraction, metric_value
from recognition_optimizer.crossform.report import (
    render_comparison_md, render_evaluation_md, render_validation_md,
)

from ._fixtures import (
    field, standard_artifact, suggestion, write_gt_artifact,
    write_predictions,
)


class CrossformEvaluationTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.gt_root, self.pred_root, _ = standard_artifact(self.tmp)
        self.dataset = load_dataset(self.gt_root)
        self.predictions = discover_predictions([self.pred_root])
        self.evaluation = evaluate(self.dataset, self.predictions)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_form_metrics_and_gaps(self) -> None:
        forms = self.evaluation["forms"]
        a = forms["form-a"]
        self.assertEqual((a["gtFields"], a["predictions"], a["matched"]), (2, 3, 2))
        self.assertEqual(a["detection"]["typeAgnostic"]["tp"], 2)
        self.assertEqual(a["detection"]["typeAgnostic"]["fp"], 1)
        self.assertEqual(a["detection"]["typeAgnostic"]["fn"], 0)
        self.assertEqual(a["labels"]["accuracy"],
                         {"value": 1.0, "numerator": 2, "denominator": 2})
        self.assertEqual(a["labels"]["precision"],
                         {"value": round(2 / 3, 6), "numerator": 2,
                          "denominator": 3})
        self.assertEqual(a["fullyCorrect"]["count"], 2)
        self.assertEqual(a["gaps"]["field"]["falsePredictions"], 1)

        b = forms["form-b"]
        self.assertEqual((b["gtFields"], b["predictions"], b["matched"]), (2, 2, 1))
        self.assertEqual(b["labels"]["accuracy"]["numerator"], 0)
        self.assertEqual(b["labels"]["coverage"],
                         {"value": 1.0, "numerator": 1, "denominator": 1})
        self.assertEqual(b["labels"]["endToEndRecall"]["numerator"], 0)
        self.assertEqual(b["gaps"]["field"]["unmatchedGt"], 1)
        self.assertEqual(b["gaps"]["label"]["labelRequiredUncorrectedE2E"], 2)
        self.assertEqual(b["gaps"]["label"]["matchedWrongNormalizedClaim"], 1)

        c = forms["form-c"]
        self.assertEqual(c["types"]["correct"], 0)
        self.assertEqual(c["detection"]["typeAgnostic"]["tp"], 1)
        self.assertEqual(c["detection"]["sameType"]["tp"], 0)
        self.assertEqual(c["detection"]["sameType"]["fp"], 1)
        self.assertEqual(c["fullyCorrect"]["count"], 0)
        self.assertEqual(c["gaps"]["type"]["wrongType"], 1)

    def test_family_and_global_aggregates(self) -> None:
        families = self.evaluation["families"]
        alpha = families["alpha"]
        self.assertEqual((alpha["gtFields"], alpha["predictions"], alpha["matched"]),
                         (4, 5, 3))
        self.assertEqual(alpha["detection"]["typeAgnostic"]["fp"], 2)
        self.assertEqual(alpha["detection"]["typeAgnostic"]["fn"], 1)
        self.assertEqual(alpha["labels"]["accuracy"],
                         {"value": round(2 / 3, 6), "numerator": 2,
                          "denominator": 3})
        self.assertEqual(alpha["labels"]["endToEndRecall"],
                         {"value": 0.5, "numerator": 2, "denominator": 4})
        self.assertEqual(alpha["labels"]["precision"]["numerator"], 2)
        self.assertEqual(alpha["labels"]["precision"]["denominator"], 5)
        self.assertEqual(alpha["fullyCorrect"]["count"], 2)
        self.assertEqual(alpha["gaps"]["field"]["falsePredictions"], 2)
        self.assertEqual(alpha["gaps"]["label"]["matchedWrongNormalizedClaim"], 1)

        beta = families["beta"]
        self.assertEqual(beta["types"]["correct"], 0)
        self.assertEqual(beta["fullyCorrect"]["count"], 0)

        overall = self.evaluation["all"]
        self.assertEqual((overall["gtFields"], overall["predictions"],
                          overall["matched"]), (5, 6, 4))
        self.assertEqual(overall["labels"]["accuracy"]["numerator"], 3)
        self.assertEqual(overall["labels"]["accuracy"]["denominator"], 4)
        self.assertEqual(overall["fullyCorrect"]["count"], 2)
        self.assertEqual(overall["fullyCorrect"]["denominator"], 5)
        self.assertEqual(overall["gaps"]["field"]["unmatchedGt"], 1)

    def test_macro_averages(self) -> None:
        over_forms = self.evaluation["macro"]["overForms"]
        self.assertAlmostEqual(over_forms["labelAccuracy"]["mean"],
                               round(2 / 3, 6), places=6)
        self.assertEqual(over_forms["labelAccuracy"]["samples"], 3)
        over_families = self.evaluation["macro"]["overFamilies"]
        self.assertAlmostEqual(over_families["labelAccuracy"]["mean"],
                               round((2 / 3 + 1.0) / 2, 6), places=6)
        self.assertEqual(over_families["labelAccuracy"]["samples"], 2)

    def test_worst_family_and_form(self) -> None:
        worst = self.evaluation["worst"]
        self.assertEqual(worst["primaryMetric"], "fullyCorrectRate")
        self.assertEqual(worst["family"]["id"], "beta")
        self.assertEqual(worst["family"]["value"], 0.0)
        self.assertEqual(worst["form"]["id"], "form-b")
        self.assertEqual(worst["form"]["value"], 0.0)

    def test_disjoint_label_gap_counts(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gt_root = root / "gt"
            pred_root = root / "pred"
            write_gt_artifact(gt_root, [
                ("form-d", "delta", "development", [
                    field("d1", 10, 10, 100, 12, "text", "Ort"),
                    field("d2", 10, 30, 100, 12, "text", "Datum"),
                ]),
            ])
            write_predictions(pred_root, "form-d", "delta", "development", [
                suggestion("d-p1", 10, 10, 100, 12, "text", None),
                suggestion("d-p2", 10, 30, 100, 12, "text", "Falsch"),
            ])
            evaluation = evaluate(load_dataset(gt_root),
                                  discover_predictions([pred_root]))
            gap = evaluation["forms"]["form-d"]["gaps"]["label"]
            self.assertEqual(gap["matchedLabeledWithoutClaim"], 1)
            self.assertEqual(gap["matchedWrongNormalizedClaim"], 1)
            self.assertEqual(gap["matchedLabeledGapTotal"], 2)
            self.assertEqual(gap["matchedLabelRequiredWithoutClaim"], 1)
            self.assertEqual(gap["matchedLabeledWithoutClaim"]
                             + gap["matchedWrongNormalizedClaim"], 2)
            self.assertEqual(
                gap["matchedLabeledGapTotal"],
                evaluation["forms"]["form-d"]["labels"]["accuracy"]["denominator"]
                - evaluation["forms"]["form-d"]["labels"]["accuracy"]["numerator"])

    def test_metric_value_helper(self) -> None:
        self.assertEqual(metric_value(self.evaluation["forms"]["form-a"],
                                      "fullyCorrectRate"),
                         {"value": 1.0, "numerator": 2, "denominator": 2})
        self.assertEqual(fraction(1, 0)["value"], 0.0)

    def test_duplicate_prediction_source_is_rejected(self) -> None:
        copy = self.tmp / "copy"
        shutil.copytree(self.pred_root, copy)
        with self.assertRaises(CrossformError):
            discover_predictions([self.pred_root, copy])

    def test_extra_prediction_form_is_recorded_not_scored(self) -> None:
        shutil.copytree(self.pred_root, self.tmp / "extra")
        write_predictions(self.tmp / "extra", "form-z", "beta", "validation",
                          [suggestion("z-p1", 10, 10, 10, 10, "checkbox", "Ja")])
        predictions = discover_predictions([self.tmp / "extra"])
        evaluation = evaluate(self.dataset, predictions)
        self.assertEqual(evaluation["dataset"]["extraForms"], ["form-z"])
        self.assertEqual(evaluation["all"]["gtFields"], 5)


class CrossformBaselineCompareTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.gt_root, self.pred_root, _ = standard_artifact(self.tmp)
        self.baseline = build_baseline(
            evaluate(load_dataset(self.gt_root),
                     discover_predictions([self.pred_root])),
            baseline_id="synthetic-baseline", base_commit="deadbeef")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _candidate(self, predictions_root: Path) -> dict:
        dataset = load_dataset(self.gt_root)
        predictions = discover_predictions([predictions_root])
        return evaluate(dataset, predictions, allow_missing=True, allow_extra=True)

    def test_identical_candidate_passes(self) -> None:
        comparison = compare_evaluation(
            self.baseline, self._candidate(self.pred_root))
        self.assertEqual(comparison["status"], "PASS")
        self.assertEqual(comparison["summary"]["regressions"], 0)
        self.assertEqual(comparison["summary"]["unchangedForms"], 3)

    def test_label_regression_is_detected(self) -> None:
        candidate_root = self.tmp / "candidate"
        shutil.copytree(self.pred_root, candidate_root)
        write_predictions(candidate_root, "form-a", "alpha", "development", [
            suggestion("a-p1", 10, 10, 100, 12, "text", "Wohnung"),
            suggestion("a-p2", 10, 30, 10, 10, "checkbox", "Ja"),
            suggestion("a-p3", 200, 200, 50, 12, "text", "Extra"),
        ])
        comparison = compare_evaluation(
            self.baseline, self._candidate(candidate_root))
        self.assertEqual(comparison["status"], "REGRESSION")
        regressions = comparison["regressions"]
        self.assertTrue(any(item["formId"] == "form-a"
                            and item["metric"] == "labelAccuracy"
                            for item in regressions))
        self.assertTrue(any(item["formId"] == "form-a"
                            and item["metric"] == "fullyCorrectRate"
                            for item in regressions))
        self.assertEqual(comparison["forms"]["form-a"]["status"], "regressed")

    def test_missing_form_is_a_regression(self) -> None:
        candidate_root = self.tmp / "missing"
        shutil.copytree(self.pred_root, candidate_root)
        (candidate_root / "forms" / "form-b.json").unlink()
        comparison = compare_evaluation(
            self.baseline, self._candidate(candidate_root))
        self.assertEqual(comparison["status"], "REGRESSION")
        self.assertEqual(comparison["summary"]["missingForms"], 1)
        self.assertTrue(any(item["metric"] == "form.missing"
                            for item in comparison["regressions"]))
        self.assertEqual(comparison["forms"]["form-b"]["status"], "missing")

    def test_gt_hash_change_is_a_dataset_mismatch(self) -> None:
        other_gt = self.tmp / "other-gt"
        shutil.copytree(self.gt_root, other_gt)
        document_path = other_gt / "development" / "form-a.json"
        document = json.loads(document_path.read_text())
        document["fields"][0]["label"] = "Nebenkosten"
        document_path.write_text(json.dumps(document))
        candidate = evaluate(load_dataset(other_gt),
                             discover_predictions([self.pred_root]),
                             allow_missing=True, allow_extra=True)
        comparison = compare_evaluation(self.baseline, candidate)
        self.assertEqual(comparison["status"], "DATASET_MISMATCH")
        self.assertGreaterEqual(len(comparison["dataset"]["gtHashMismatches"]), 1)

    def test_markdown_renderers_are_deterministic(self) -> None:
        comparison = compare_evaluation(
            self.baseline, self._candidate(self.pred_root))
        first = render_comparison_md(comparison, title="compare")
        second = render_comparison_md(comparison, title="compare")
        self.assertEqual(first, second)
        self.assertIn("Per-form status", first)
        evaluation_md = render_evaluation_md(self.baseline, title="baseline")
        self.assertIn("Macro averages", evaluation_md)
        self.assertIn("Field, label and type gaps", evaluation_md)


class CrossformValidationTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.gt_root, self.pred_root, _ = standard_artifact(self.tmp)
        self.evaluation = evaluate(load_dataset(self.gt_root),
                                   discover_predictions([self.pred_root]))
        self.metrics_dir = self.tmp / "metrics"
        self.metrics_dir.mkdir()
        for form_id, block in self.evaluation["forms"].items():
            (self.metrics_dir / f"{form_id}.metrics.json").write_text(
                json.dumps(self._reference(block), indent=1))

    def tearDown(self) -> None:
        self._tmp.cleanup()

    @staticmethod
    def _reference(block: dict) -> dict:
        return {
            "suiteId": f"fex-de-corpus-gt-{block['id']}",
            "matching": {"gtFields": block["gtFields"],
                         "matchedPairs": block["matched"]},
            "predictions": {"count": block["predictions"]},
            "detection": {
                "typeAgnostic": block["detection"]["typeAgnostic"],
                "sameType": block["detection"]["sameType"],
            },
            "labels": block["labels"],
            "types": {"correct": block["types"]["correct"],
                      "matchedPairs": block["types"]["matchedPairs"]},
            "counts": {"fullyCorrect": {
                "count": block["fullyCorrect"]["count"],
                "denominator": block["fullyCorrect"]["denominator"],
            }},
            "gt": {"document": {"note": "converted from FEX-DE corpus GT 1.1.0"}},
        }

    def test_matching_reference_passes(self) -> None:
        validation = validate_against_reference(
            self.evaluation, reference_metrics_dir=self.metrics_dir)
        self.assertEqual(validation["status"], "PASS")
        self.assertEqual(validation["mismatches"], [])
        self.assertEqual(validation["checked"]["forms"], 3)
        self.assertGreater(validation["checked"]["values"], 30)
        self.assertEqual(
            validation["presentationDifferences"]["suiteIdConvention"]["count"], 3)

    def test_corrupted_reference_is_reported(self) -> None:
        path = self.metrics_dir / "form-a.metrics.json"
        reference = json.loads(path.read_text())
        reference["matching"]["gtFields"] = 99
        path.write_text(json.dumps(reference))
        validation = validate_against_reference(
            self.evaluation, reference_metrics_dir=self.metrics_dir)
        self.assertEqual(validation["status"], "MISMATCH")
        self.assertEqual(validation["mismatches"][0],
                         {"formId": "form-a", "path": "gtFields",
                          "evaluation": 2, "reference": 99})
        markdown = render_validation_md(validation, title="validation")
        self.assertIn("MISMATCH", markdown)

    def test_summary_comparison(self) -> None:
        summary = {
            "perForm": [],
            "families": {},
            "allGtForms": {
                "gtFields": self.evaluation["all"]["gtFields"],
                "predictions": self.evaluation["all"]["predictions"],
                "matched": self.evaluation["all"]["matched"],
                "detectionTypeAgnostic": self.evaluation["all"]["detection"]["typeAgnostic"],
                "detectionSameType": self.evaluation["all"]["detection"]["sameType"],
                "labelAccuracy": self.evaluation["all"]["labels"]["accuracy"],
                "labelCoverage": self.evaluation["all"]["labels"]["coverage"],
                "endToEndLabelRecall": self.evaluation["all"]["labels"]["endToEndRecall"],
                "labelPrecision": self.evaluation["all"]["labels"]["precision"],
                "exactLabelMatch": self.evaluation["all"]["labels"]["exactMatch"],
                "normalizedLabelMatch": self.evaluation["all"]["labels"]["normalizedMatch"],
                "typeAccuracy": self.evaluation["all"]["types"]["accuracy"],
                "fullyCorrect": {
                    "count": self.evaluation["all"]["fullyCorrect"]["count"],
                    "denominator": self.evaluation["all"]["fullyCorrect"]["denominator"],
                },
            },
        }
        for form_id, block in self.evaluation["forms"].items():
            summary["perForm"].append({
                "id": form_id,
                "gtFields": block["gtFields"],
                "predictions": block["predictions"],
                "matched": block["matched"],
                "detectionTypeAgnostic": block["detection"]["typeAgnostic"],
                "labelAccuracy": block["labels"]["accuracy"],
                "labelCoverage": block["labels"]["coverage"],
                "endToEndLabelRecall": block["labels"]["endToEndRecall"],
                "labelPrecision": block["labels"]["precision"],
                "exactLabelMatch": block["labels"]["exactMatch"],
                "normalizedLabelMatch": block["labels"]["normalizedMatch"],
                "typeAccuracy": block["types"]["accuracy"],
                "fullyCorrect": {
                    "count": block["fullyCorrect"]["count"],
                    "denominator": block["fullyCorrect"]["denominator"],
                },
            })
        for family, block in self.evaluation["families"].items():
            summary["families"][family] = {
                "gtFields": block["gtFields"],
                "predictions": block["predictions"],
                "matched": block["matched"],
                "detectionTypeAgnostic": block["detection"]["typeAgnostic"],
                "detectionSameType": block["detection"]["sameType"],
                "labelAccuracy": block["labels"]["accuracy"],
                "labelCoverage": block["labels"]["coverage"],
                "endToEndLabelRecall": block["labels"]["endToEndRecall"],
                "labelPrecision": block["labels"]["precision"],
                "exactLabelMatch": block["labels"]["exactMatch"],
                "normalizedLabelMatch": block["labels"]["normalizedMatch"],
                "typeAccuracy": block["types"]["accuracy"],
                "fullyCorrect": {
                    "count": block["fullyCorrect"]["count"],
                    "denominator": block["fullyCorrect"]["denominator"],
                },
            }
        path = self.tmp / "summary.json"
        path.write_text(json.dumps(summary))
        validation = validate_against_reference(
            self.evaluation, reference_summary=path)
        self.assertEqual(validation["status"], "PASS")
        self.assertEqual(validation["checked"]["summaryForms"], 3)
        self.assertEqual(validation["checked"]["summaryFamilies"], 2)


if __name__ == "__main__":
    unittest.main()
