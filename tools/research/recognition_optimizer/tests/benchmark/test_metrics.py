import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
REPO_ROOT = PACKAGE_ROOT.parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))

from recognition_optimizer.benchmark.metrics import (  # noqa: E402
    compute_metrics, match_pairs, normalize_label, rate,
)
from recognition_optimizer.benchmark.runs import (  # noqa: E402
    load_field_ground_truth, load_prediction_run,
)

FIXTURES = REPO_ROOT / "tools" / "metrics" / "testdata" / "field_metrics"


def truth(name):
    return load_field_ground_truth(FIXTURES / name)


def run(name):
    return load_prediction_run(FIXTURES / name)


def metrics(gt_name, run_name, baseline_name=None):
    baseline = run(baseline_name).predictions if baseline_name else None
    observation = run(run_name)
    return compute_metrics(
        truth(gt_name), observation.predictions,
        ocr_page_index=observation.ocr_page_index,
        ocr_lines=observation.ocr_lines, baseline=baseline)


class MetricSemanticsTest(unittest.TestCase):
    def assertRate(self, block, value=None, numerator=None, denominator=None):
        for key in ("value", "numerator", "denominator"):
            self.assertIn(key, block)
        if value is not None:
            self.assertAlmostEqual(block["value"], value, places=6)
        if numerator is not None:
            self.assertEqual(block["numerator"], numerator)
        if denominator is not None:
            self.assertEqual(block["denominator"], denominator)

    def test_perfect_case(self):
        report = metrics("perfect.gt.json", "perfect.run.json")
        self.assertEqual(report["gt"]["fieldCount"], 3)
        self.assertEqual(report["gt"]["labelRequiredCount"], 2)
        labels = report["labels"]
        self.assertRate(labels["accuracy"], 1.0, 3, 3)
        self.assertRate(labels["coverage"], 1.0, 2, 2)
        self.assertRate(labels["endToEndRecall"], 1.0, 2, 2)
        self.assertRate(labels["precision"], 1.0, 3, 3)
        self.assertRate(labels["exactMatch"], 1.0, 3, 3)
        self.assertRate(labels["normalizedMatch"], 1.0, 3, 3)
        for variant in ("typeAgnostic", "sameType"):
            block = report["detection"][variant]
            self.assertEqual((block["tp"], block["fp"], block["fn"]), (3, 0, 0))
        self.assertEqual(report["geometry"]["matchedPairs"], 3)
        self.assertAlmostEqual(report["geometry"]["iou"]["mean"], 1.0, places=6)
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 3)
        self.assertEqual(report["ocr"]["status"], "RUN")
        self.assertAlmostEqual(report["ocr"]["cer"]["value"], 0.0)
        self.assertEqual(report["transition"]["status"], "NOT_RUN")

    def test_all_wrong_case(self):
        report = metrics("wrong.gt.json", "wrong.run.json")
        labels = report["labels"]
        self.assertRate(labels["accuracy"], 0.5, 1, 2)
        self.assertRate(labels["coverage"], 1.0, 2, 2)
        self.assertRate(labels["endToEndRecall"], 0.5, 1, 2)
        self.assertRate(labels["precision"], 1 / 3, 1, 3)
        self.assertAlmostEqual(labels["f1"], 0.4, places=6)
        self.assertRate(labels["exactMatch"], 0.5, 1, 2)
        self.assertRate(labels["normalizedMatch"], 0.5, 1, 2)
        self.assertEqual(
            (report["detection"]["typeAgnostic"]["tp"],
             report["detection"]["typeAgnostic"]["fp"],
             report["detection"]["typeAgnostic"]["fn"]), (2, 1, 1))
        self.assertEqual(
            (report["detection"]["sameType"]["tp"],
             report["detection"]["sameType"]["fp"],
             report["detection"]["sameType"]["fn"]), (1, 2, 2))
        self.assertEqual(report["counts"]["gtMissing"]["count"]
                         if "count" in report["counts"]["gtMissing"]
                         else report["counts"]["gtMissing"]["numerator"], 1)
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 1)

    def test_duplicates_and_ambiguous_claims(self):
        report = metrics("duplicates.gt.json", "duplicates.run.json")
        duplicates = report["matching"]["duplicateAssociations"]
        self.assertEqual(duplicates["gtFieldsWithMultiplePredictions"], 1)
        self.assertEqual(duplicates["predictionsMatchingMultipleFields"], 1)
        self.assertEqual(duplicates["gtMultiplicity"][0]["gtId"], "f1")
        self.assertEqual(duplicates["gtMultiplicity"][0]["predictionIds"], ["p1", "p3"])
        ambiguous = report["labels"]["ambiguousClaims"]
        self.assertEqual(ambiguous["count"], 1)
        self.assertEqual(ambiguous["groups"][0]["label"], "betrag")
        self.assertEqual(ambiguous["groups"][0]["fieldIds"], ["f1", "f2"])
        self.assertRate(report["labels"]["precision"], 0.5, 2, 4)
        self.assertRate(report["labels"]["endToEndRecall"], 1 / 3, 1, 3)
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 2)

    def test_exact_and_normalized_match_differ(self):
        report = metrics("labels.gt.json", "labels.run.json")
        self.assertRate(report["labels"]["exactMatch"], 1 / 3, 1, 3)
        self.assertRate(report["labels"]["normalizedMatch"], 1.0, 3, 3)
        self.assertRate(report["labels"]["accuracy"], 1.0, 3, 3)

    def test_geometry_values(self):
        report = metrics("geometry.gt.json", "geometry.run.json")
        geometry = report["geometry"]
        self.assertAlmostEqual(
            geometry["iou"]["mean"],
            (0.6494845360824743 + 0.8181818181818182 + 1.0) / 3, places=6)
        self.assertAlmostEqual(geometry["iou"]["median"], 0.8181818181818182, places=6)
        self.assertAlmostEqual(geometry["dx"]["mean"], 14 / 3, places=6)
        self.assertAlmostEqual(geometry["dy"]["mean"], 2 / 3, places=6)
        self.assertAlmostEqual(geometry["widthDeviation"]["mean"], 4 / 3, places=6)

    def test_ocr_cer_and_wer(self):
        report = metrics("ocr.gt.json", "ocr.run.json")
        ocr = report["ocr"]
        self.assertAlmostEqual(ocr["cer"]["value"], 1 / 23, places=6)
        self.assertEqual((ocr["cer"]["edits"], ocr["cer"]["denominator"]), (1, 23))
        self.assertAlmostEqual(ocr["wer"]["value"], 1 / 5, places=6)
        self.assertEqual((ocr["wer"]["edits"], ocr["wer"]["denominator"]), (1, 5))

    def test_transition_matrix_and_unmatched(self):
        report = metrics("transition.gt.json", "transition.current.json",
                         "transition.baseline.json")
        transition = report["transition"]
        self.assertEqual(transition["status"], "RUN")
        self.assertEqual(sum(transition["cells"].values()), 9)
        for name, count in transition["cells"].items():
            self.assertEqual(count, 1, name)
        self.assertEqual(transition["unmatched"], {"count": 1, "denominator": 7})
        states = {row["id"]: (row["before"], row["after"])
                  for row in transition["fields"]}
        self.assertEqual(states["f1"], ("correct", "correct"))
        self.assertEqual(states["f5"], ("wrong", "missing"))
        self.assertEqual(states["f9"], ("missing", "missing"))

    def test_empty_case(self):
        report = metrics("empty.gt.json", "empty.run.json")
        self.assertEqual(report["matching"]["matchedPairs"], 0)
        for name in ("accuracy", "coverage", "endToEndRecall", "precision",
                     "exactMatch", "normalizedMatch"):
            self.assertRate(report["labels"][name], 0.0, 0, 0)
        self.assertEqual(report["ocr"]["missingInput"], "gt.textLines")

    def test_matched_label_without_claim_lowers_accuracy_only(self):
        document = json.loads((FIXTURES / "perfect.gt.json").read_text())
        document["fields"][0]["label"] = None
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "unproven.gt.json"
            path.write_text(json.dumps(document), encoding="utf-8")
            observation = run("perfect.run.json")
            report = compute_metrics(
                load_field_ground_truth(path), observation.predictions,
                ocr_page_index=observation.ocr_page_index,
                ocr_lines=observation.ocr_lines)
        self.assertRate(report["labels"]["accuracy"], 1.0, 2, 2)
        self.assertRate(report["labels"]["endToEndRecall"], 0.5, 1, 2)
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 2)

    def test_normalization_contract(self):
        self.assertEqual(normalize_label("Höhe der (Brutto-)"),
                         "hoehe der brutto")
        self.assertEqual(normalize_label("Straße / Straße"),
                         "strasse strasse")
        self.assertEqual(normalize_label("  Betrag:\n250 EUR "),
                         "betrag 250 eur")

    def test_normalizer_is_pinned_to_the_official_module(self):
        from recognition_optimizer import normalization
        self.assertIs(normalize_label, normalization.normalize_label)

    def test_official_normalizer_does_not_rejoin_soft_hyphen_words(self):
        from recognition_optimizer.assignment.text import canonical_text
        printed = "Staatsange\u00adhörigkeit"
        self.assertEqual(normalize_label(printed), "staatsange hoerigkeit")
        self.assertEqual(canonical_text(printed), "staatsangehoerigkeit")

    def test_matching_is_deterministic_and_tie_broken_by_order(self):
        gt = truth("duplicates.gt.json")
        predictions = run("duplicates.run.json").predictions
        first = match_pairs(gt.gt_fields, predictions)
        second = match_pairs(gt.gt_fields, predictions)
        self.assertEqual(first, second)
        self.assertEqual([pair[0] for pair in first], sorted(pair[0] for pair in first))

    def test_rate_rounding_is_stable(self):
        self.assertEqual(rate(1, 3), {"value": 0.333333, "numerator": 1,
                                      "denominator": 3})
        self.assertEqual(rate(0, 0), {"value": 0.0, "numerator": 0,
                                      "denominator": 0})


if __name__ == "__main__":
    unittest.main()
