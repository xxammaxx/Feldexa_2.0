#!/usr/bin/env python3
"""Host regression tests for the separated field metrics CLI.

Every case runs the real `tools/metrics/field_metrics.dart` on the committed
synthetic fixtures under `tools/metrics/testdata/field_metrics/`. The fixtures
contain no corpus PDF and no personal data, and no prediction is used as
ground truth.

Covered metric families: label accuracy/coverage/end-to-end recall/precision/
F1, exact and normalized label match, detection precision/recall/F1
(type-agnostic and same-type), geometric agreement, type accuracy with a
confusion matrix, missing/false/duplicate/ambiguous counts, fully correct
fields, OCR CER/WER, the nine baseline transition cells plus the unmatched
bucket, byte determinism, and fail-closed GT validation.

Run:
  python3 -m unittest tools.metrics.test_field_metrics -v
  # or
  python3 -m unittest discover -s tools/metrics -p 'test_field_metrics.py' -v
"""

import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools" / "metrics" / "field_metrics.dart"
SCHEMA = ROOT / "tools" / "metrics" / "gt" / "field-gt.v1.schema.json"
FIXTURES = ROOT / "tools" / "metrics" / "testdata" / "field_metrics"
DART = (
    os.environ.get("DART")
    or shutil.which("dart")
    or str(pathlib.Path.home() / "flutter" / "bin" / "dart")
)


def fixture(name):
    return FIXTURES / name


def read_json(path):
    return json.loads(pathlib.Path(path).read_text(encoding="utf-8"))


class FieldMetricsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not pathlib.Path(DART).exists():
            raise unittest.SkipTest("dart SDK is not available")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = pathlib.Path(self.temp.name)

    def invoke(self, gt, run, baseline=None, gt_format=None, out_name="out.json"):
        output = self.directory / out_name
        arguments = [
            DART,
            "run",
            str(TOOL),
            "--run",
            str(run),
            "--gt",
            str(gt),
            "--output",
            str(output),
        ]
        if baseline is not None:
            arguments += ["--baseline", str(baseline)]
        if gt_format is not None:
            arguments += ["--gt-format", gt_format]
        result = subprocess.run(
            arguments, cwd=str(ROOT), capture_output=True, text=True
        )
        return result, output

    def report(self, gt, run, baseline=None, gt_format=None):
        result, output = self.invoke(gt, run, baseline=baseline, gt_format=gt_format)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(output.exists(), result.stderr)
        return read_json(output)

    def assertRate(self, rate, value=None, numerator=None, denominator=None):
        self.assertIsInstance(rate, dict)
        for key in ("value", "numerator", "denominator"):
            self.assertIn(key, rate)
        if value is not None:
            self.assertAlmostEqual(rate["value"], value, places=9)
        if numerator is not None:
            self.assertEqual(rate["numerator"], numerator)
        if denominator is not None:
            self.assertEqual(rate["denominator"], denominator)

    # -- schema contract ---------------------------------------------------

    def test_gt_schema_is_versioned_and_rejects_product_provenance(self):
        schema = read_json(SCHEMA)
        self.assertTrue(schema["$schema"].startswith("https://json-schema.org/"))
        self.assertEqual(schema["properties"]["schemaVersion"]["const"], 1)
        self.assertEqual(
            schema["$defs"]["provenance"]["properties"]["kind"]["enum"],
            ["manual", "vector", "synthetic"],
        )
        self.assertIn("labelRequired", schema["$defs"]["field"]["required"])
        self.assertIn("verification", schema["$defs"]["field"]["required"])
        self.assertIn("textLines", schema["properties"])

    # -- metric families ---------------------------------------------------

    def test_perfect_case_all_metric_families(self):
        report = self.report(fixture("perfect.gt.json"), fixture("perfect.run.json"))
        self.assertEqual(report["metricsSchemaVersion"], 1)
        self.assertEqual(report["gt"]["fieldCount"], 3)
        self.assertEqual(report["gt"]["labelRequiredCount"], 2)
        self.assertEqual(report["gt"]["verification"]["verified"], 3)
        self.assertIsNone(report["gt"]["adaptedFrom"])
        labels = report["labels"]
        self.assertRate(labels["accuracy"], 1.0, 3, 3)
        self.assertRate(labels["coverage"], 1.0, 2, 2)
        self.assertRate(labels["endToEndRecall"], 1.0, 2, 2)
        self.assertRate(labels["precision"], 1.0, 3, 3)
        self.assertAlmostEqual(labels["f1"], 1.0, places=9)
        self.assertRate(labels["exactMatch"], 1.0, 3, 3)
        self.assertRate(labels["normalizedMatch"], 1.0, 3, 3)
        self.assertEqual(labels["ambiguousClaims"]["count"], 0)
        self.assertEqual(labels["ambiguousClaims"]["groups"], [])
        detection = report["detection"]
        for variant in ("typeAgnostic", "sameType"):
            block = detection[variant]
            self.assertEqual(
                (block["tp"], block["fp"], block["fn"]), (3, 0, 0), variant
            )
            self.assertRate(block["precision"], 1.0, 3, 3)
            self.assertRate(block["recall"], 1.0, 3, 3)
            self.assertAlmostEqual(block["f1"], 1.0, places=9)
        geometry = report["geometry"]
        self.assertEqual(geometry["matchedPairs"], 3)
        for key in (
            "iou",
            "dx",
            "dy",
            "cornerDistance",
            "widthDeviation",
            "heightDeviation",
        ):
            self.assertEqual(geometry[key]["samples"], 3, key)
        self.assertAlmostEqual(geometry["iou"]["mean"], 1.0, places=9)
        self.assertAlmostEqual(geometry["iou"]["median"], 1.0, places=9)
        self.assertAlmostEqual(geometry["dx"]["mean"], 0.0, places=9)
        self.assertAlmostEqual(geometry["cornerDistance"]["median"], 0.0, places=9)
        self.assertRate(report["types"]["accuracy"], 1.0, 3, 3)
        matrix = {
            (row["gtType"], row["predictedType"]): row["count"]
            for row in report["types"]["confusionMatrix"]
        }
        self.assertEqual(matrix[("text", "text")], 1)
        self.assertEqual(matrix[("number", "number")], 1)
        self.assertEqual(matrix[("checkbox", "checkbox")], 1)
        counts = report["counts"]
        self.assertEqual(counts["gtMissing"]["count"], 0)
        self.assertEqual(counts["gtMissingLabelRequired"]["count"], 0)
        self.assertEqual(counts["falsePredictions"]["count"], 0)
        self.assertEqual(counts["fullyCorrect"]["count"], 3)
        self.assertEqual(counts["fullyCorrect"]["denominator"], 3)
        self.assertRate(counts["fullyCorrect"]["rate"], 1.0, 3, 3)
        self.assertEqual(report["ocr"]["status"], "RUN")
        self.assertAlmostEqual(report["ocr"]["cer"]["value"], 0.0, places=9)
        self.assertAlmostEqual(report["ocr"]["wer"]["value"], 0.0, places=9)
        self.assertEqual(report["transition"]["status"], "NOT_RUN")
        self.assertEqual(report["transition"]["missingInput"], "--baseline")

    def test_label_required_but_unproven_is_measurable(self):
        document = read_json(fixture("perfect.gt.json"))
        document["fields"][0]["label"] = None
        gt = self.directory / "unproven.gt.json"
        gt.write_text(json.dumps(document), encoding="utf-8")
        report = self.report(gt, fixture("perfect.run.json"))
        labels = report["labels"]
        # The null label stays in the end-to-end denominator and can never match.
        self.assertRate(labels["endToEndRecall"], 0.5, 1, 2)
        self.assertRate(labels["coverage"], 1.0, 2, 2)
        self.assertRate(labels["accuracy"], 1.0, 2, 2)
        self.assertEqual(
            report["counts"]["fullyCorrect"]["count"], 2,
            "the unproven-label field is not fully correct; the optional-label field is",
        )

    def test_empty_case_emits_zero_rates_with_zero_denominators(self):
        report = self.report(fixture("empty.gt.json"), fixture("empty.run.json"))
        self.assertEqual(report["gt"]["fieldCount"], 0)
        self.assertEqual(report["matching"]["matchedPairs"], 0)
        for name in (
            "accuracy",
            "coverage",
            "endToEndRecall",
            "precision",
            "exactMatch",
            "normalizedMatch",
        ):
            self.assertRate(report["labels"][name], 0.0, 0, 0)
        self.assertEqual(report["labels"]["f1"], 0.0)
        for variant in ("typeAgnostic", "sameType"):
            block = report["detection"][variant]
            self.assertEqual((block["tp"], block["fp"], block["fn"]), (0, 0, 0))
            self.assertRate(block["precision"], 0.0, 0, 0)
            self.assertRate(block["recall"], 0.0, 0, 0)
        self.assertEqual(report["geometry"]["matchedPairs"], 0)
        self.assertIsNone(report["geometry"]["iou"]["mean"])
        self.assertIsNone(report["geometry"]["iou"]["median"])
        self.assertEqual(report["types"]["confusionMatrix"], [])
        self.assertRate(report["types"]["accuracy"], 0.0, 0, 0)
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 0)
        self.assertRate(report["counts"]["fullyCorrect"]["rate"], 0.0, 0, 0)
        self.assertEqual(report["ocr"]["status"], "NOT_RUN")
        self.assertEqual(report["ocr"]["missingInput"], "gt.textLines")

    def test_all_wrong_case_counts_and_rates(self):
        report = self.report(fixture("wrong.gt.json"), fixture("wrong.run.json"))
        labels = report["labels"]
        self.assertRate(labels["accuracy"], 0.5, 1, 2)
        self.assertRate(labels["coverage"], 1.0, 2, 2)
        self.assertRate(labels["endToEndRecall"], 0.5, 1, 2)
        self.assertRate(labels["precision"], 1 / 3, 1, 3)
        self.assertAlmostEqual(labels["f1"], 0.4, places=9)
        self.assertRate(labels["exactMatch"], 0.5, 1, 2)
        self.assertRate(labels["normalizedMatch"], 0.5, 1, 2)
        type_agnostic = report["detection"]["typeAgnostic"]
        self.assertEqual((type_agnostic["tp"], type_agnostic["fp"], type_agnostic["fn"]), (2, 1, 1))
        self.assertRate(type_agnostic["precision"], 2 / 3, 2, 3)
        self.assertRate(type_agnostic["recall"], 2 / 3, 2, 3)
        self.assertAlmostEqual(type_agnostic["f1"], 2 / 3, places=9)
        same_type = report["detection"]["sameType"]
        self.assertEqual((same_type["tp"], same_type["fp"], same_type["fn"]), (1, 2, 2))
        self.assertRate(same_type["precision"], 1 / 3, 1, 3)
        self.assertRate(same_type["recall"], 1 / 3, 1, 3)
        self.assertAlmostEqual(same_type["f1"], 1 / 3, places=9)
        self.assertRate(report["types"]["accuracy"], 0.5, 1, 2)
        counts = report["counts"]
        self.assertEqual(counts["gtMissing"]["count"], 1)
        self.assertEqual(counts["gtMissingLabelRequired"]["count"], 0)
        self.assertEqual(counts["falsePredictions"]["count"], 1)
        self.assertEqual(counts["fullyCorrect"]["count"], 1)
        self.assertEqual(counts["fullyCorrect"]["denominator"], 3)

    def test_duplicates_and_ambiguous_label_claims(self):
        report = self.report(
            fixture("duplicates.gt.json"), fixture("duplicates.run.json")
        )
        duplicates = report["matching"]["duplicateAssociations"]
        self.assertEqual(duplicates["gtFieldsWithMultiplePredictions"], 1)
        self.assertEqual(duplicates["predictionsMatchingMultipleFields"], 1)
        self.assertEqual(duplicates["gtMultiplicity"][0]["gtId"], "f1")
        self.assertEqual(duplicates["gtMultiplicity"][0]["predictionIds"], ["p1", "p3"])
        self.assertEqual(duplicates["predictionMultiplicity"][0]["predictionId"], "p4")
        self.assertEqual(duplicates["predictionMultiplicity"][0]["gtIds"], ["f4", "f5"])
        ambiguous = report["labels"]["ambiguousClaims"]
        self.assertEqual(ambiguous["count"], 1)
        self.assertEqual(len(ambiguous["groups"]), 1)
        group = ambiguous["groups"][0]
        self.assertEqual(group["pageIndex"], 0)
        self.assertEqual(group["rowGroup"], "row-1")
        self.assertEqual(group["label"], "betrag")
        self.assertEqual(group["fieldIds"], ["f1", "f2"])
        self.assertRate(report["labels"]["coverage"], 1.0, 2, 2)
        self.assertRate(report["labels"]["endToEndRecall"], 1 / 3, 1, 3)
        self.assertRate(report["labels"]["precision"], 0.5, 2, 4)
        self.assertEqual(report["counts"]["gtMissing"]["count"], 2)
        self.assertEqual(report["counts"]["falsePredictions"]["count"], 1)
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 2)

    def test_ambiguity_on_optional_label_fields(self):
        report = self.report(
            fixture("ambiguity.gt.json"), fixture("ambiguity.run.json")
        )
        ambiguous = report["labels"]["ambiguousClaims"]
        self.assertEqual(ambiguous["count"], 1)
        self.assertEqual(len(ambiguous["groups"]), 1)
        group = ambiguous["groups"][0]
        self.assertEqual(group["pageIndex"], 0)
        self.assertEqual(group["rowGroup"], "row-1")
        self.assertEqual(group["label"], "betrag")
        self.assertEqual(group["fieldIds"], ["o1", "o2"])
        self.assertRate(
            report["counts"]["ambiguousLabelClaims"]["rate"], 0.5, 1, 2
        )
        self.assertRate(report["labels"]["normalizedMatch"], 1.0, 2, 2)
        self.assertRate(report["labels"]["exactMatch"], 0.0, 0, 2)

    def test_exact_and_normalized_label_match_differ(self):
        report = self.report(fixture("labels.gt.json"), fixture("labels.run.json"))
        self.assertRate(report["labels"]["exactMatch"], 1 / 3, 1, 3)
        self.assertRate(report["labels"]["normalizedMatch"], 1.0, 3, 3)
        self.assertRate(report["labels"]["accuracy"], 1.0, 3, 3)

    def test_geometry_deviations(self):
        report = self.report(fixture("geometry.gt.json"), fixture("geometry.run.json"))
        geometry = report["geometry"]
        self.assertEqual(geometry["matchedPairs"], 3)
        self.assertAlmostEqual(geometry["iou"]["mean"], (0.6494845360824743 + 0.8181818181818182 + 1.0) / 3, places=9)
        self.assertAlmostEqual(geometry["iou"]["median"], 0.8181818181818182, places=9)
        self.assertAlmostEqual(geometry["dx"]["mean"], 14 / 3, places=9)
        self.assertAlmostEqual(geometry["dx"]["median"], 4.0, places=9)
        self.assertAlmostEqual(geometry["dy"]["mean"], 2 / 3, places=9)
        self.assertAlmostEqual(geometry["dy"]["median"], 0.0, places=9)
        self.assertAlmostEqual(
            geometry["cornerDistance"]["mean"],
            (6.708203932499369 + 10.0 + 0.0) / 3,
            places=9,
        )
        self.assertAlmostEqual(geometry["widthDeviation"]["mean"], 4 / 3, places=9)
        self.assertAlmostEqual(geometry["heightDeviation"]["median"], 0.0, places=9)

    def test_ocr_cer_and_wer(self):
        report = self.report(fixture("ocr.gt.json"), fixture("ocr.run.json"))
        ocr = report["ocr"]
        self.assertEqual(ocr["status"], "RUN")
        self.assertAlmostEqual(ocr["cer"]["value"], 1 / 23, places=9)
        self.assertEqual(ocr["cer"]["edits"], 1)
        self.assertEqual(ocr["cer"]["denominator"], 23)
        self.assertAlmostEqual(ocr["wer"]["value"], 1 / 5, places=9)
        self.assertEqual(ocr["wer"]["edits"], 1)
        self.assertEqual(ocr["wer"]["denominator"], 5)
        self.assertEqual(ocr["lines"]["gt"], 2)
        self.assertEqual(ocr["lines"]["ocr"], 2)

    # -- transition matrix -------------------------------------------------

    def test_transition_matrix_all_cells_and_unmatched_bucket(self):
        report = self.report(
            fixture("transition.gt.json"),
            fixture("transition.current.json"),
            baseline=fixture("transition.baseline.json"),
        )
        transition = report["transition"]
        self.assertEqual(transition["status"], "RUN")
        cells = transition["cells"]
        self.assertEqual(
            list(cells),
            [
                "correct->correct",
                "correct->wrong",
                "correct->missing",
                "wrong->correct",
                "wrong->wrong",
                "wrong->missing",
                "missing->correct",
                "missing->wrong",
                "missing->missing",
            ],
        )
        for name, count in cells.items():
            self.assertEqual(count, 1, name)
        self.assertEqual(sum(cells.values()), 9)
        self.assertEqual(transition["universe"], 9)
        self.assertEqual(transition["unmatched"]["count"], 1)
        self.assertEqual(transition["unmatched"]["denominator"], 7)
        self.assertEqual(transition["baselineMatched"], 6)
        states = {
            row["id"]: (row["before"], row["after"])
            for row in transition["fields"]
        }
        self.assertEqual(
            states,
            {
                "f1": ("correct", "correct"),
                "f2": ("correct", "wrong"),
                "f3": ("correct", "missing"),
                "f4": ("wrong", "correct"),
                "f5": ("wrong", "missing"),
                "f6": ("wrong", "wrong"),
                "f7": ("missing", "correct"),
                "f8": ("missing", "wrong"),
                "f9": ("missing", "missing"),
            },
        )
        self.assertEqual(report["counts"]["fullyCorrect"]["count"], 3)
        self.assertEqual(report["counts"]["gtMissing"]["count"], 3)

    # -- adapters ----------------------------------------------------------

    def test_existing_wohngeld_run_schema_is_accepted(self):
        report = self.report(
            fixture("perfect.gt.json"), fixture("perfect.wohngeld.run.json")
        )
        self.assertRate(report["labels"]["accuracy"], 1.0, 3, 3)
        self.assertRate(report["labels"]["endToEndRecall"], 1.0, 2, 2)
        self.assertEqual(report["predictions"]["count"], 3)
        self.assertEqual(report["ocr"]["status"], "RUN")

    def test_checkbox_gt_v2_adapter(self):
        report = self.report(
            fixture("adapter.checkbox-gt.json"),
            fixture("adapter.run.json"),
            gt_format="checkbox-gt-v2",
        )
        self.assertEqual(report["gt"]["adaptedFrom"], "checkbox-gt-v2")
        self.assertEqual(report["gt"]["fieldCount"], 3)
        self.assertEqual(report["gt"]["labelRequiredCount"], 0)
        self.assertEqual(report["gt"]["provenance"]["kind"], "vector")
        self.assertEqual(report["gt"]["verification"]["verified"], 3)
        detection = report["detection"]["typeAgnostic"]
        self.assertEqual((detection["tp"], detection["fp"], detection["fn"]), (2, 1, 1))
        self.assertRate(detection["precision"], 2 / 3, 2, 3)
        self.assertRate(detection["recall"], 2 / 3, 2, 3)
        self.assertRate(report["labels"]["accuracy"], 0.0, 0, 0)

    def test_auto_format_detects_json_array_as_checkbox_gt(self):
        report = self.report(
            fixture("adapter.checkbox-gt.json"), fixture("adapter.run.json")
        )
        self.assertEqual(report["gt"]["adaptedFrom"], "checkbox-gt-v2")
        self.assertEqual(report["gt"]["fieldCount"], 3)

    # -- determinism and fail-closed input ---------------------------------

    def test_output_is_byte_identical_for_identical_input(self):
        first, first_path = self.invoke(
            fixture("transition.gt.json"),
            fixture("transition.current.json"),
            baseline=fixture("transition.baseline.json"),
            out_name="first.json",
        )
        second, second_path = self.invoke(
            fixture("transition.gt.json"),
            fixture("transition.current.json"),
            baseline=fixture("transition.baseline.json"),
            out_name="second.json",
        )
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(first_path.read_bytes(), second_path.read_bytes())
        report = read_json(first_path)
        self.assertEqual(
            list(report),
            [
                "metricsSchemaVersion",
                "suiteId",
                "gt",
                "predictions",
                "matching",
                "labels",
                "detection",
                "geometry",
                "types",
                "counts",
                "ocr",
                "transition",
            ],
        )

    def assert_malformed(self, name):
        path = FIXTURES / "malformed" / name
        output = self.directory / f"{path.stem}.out.json"
        result = subprocess.run(
            [
                DART,
                "run",
                str(TOOL),
                "--run",
                str(fixture("perfect.run.json")),
                "--gt",
                str(path),
                "--output",
                str(output),
            ],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse(output.exists(), f"{name} wrote output")
        self.assertTrue(result.stderr.strip(), f"{name} was silent")
        return result

    def test_embedded_field_prediction_is_rejected(self):
        result = self.assert_malformed("field-prediction.json")
        self.assertIn("unknown key", result.stderr)
        self.assertIn("prediction", result.stderr)

    def test_embedded_document_run_is_rejected(self):
        result = self.assert_malformed("document-run.json")
        self.assertIn("unknown key", result.stderr)
        self.assertIn("document", result.stderr)

    def test_product_provenance_run_key_is_rejected(self):
        result = self.assert_malformed("provenance-product-run.json")
        self.assertIn("unknown key", result.stderr)
        self.assertIn("provenance", result.stderr)

    def test_page_product_predictions_are_rejected(self):
        result = self.assert_malformed("page-product-predictions.json")
        self.assertIn("unknown key", result.stderr)
        self.assertIn("pages[0]", result.stderr)

    def test_malformed_gt_fails_closed(self):
        malformed = FIXTURES / "malformed"
        for path in sorted(malformed.glob("*.json")):
            with self.subTest(path=path.name):
                self.assert_malformed(path.name)

    # -- P3 regressions ----------------------------------------------------

    def test_document_note_is_preserved(self):
        data = read_json(fixture("perfect.gt.json"))
        data["document"]["note"] = "vector-derived labels, reviewed by hand"
        gt = self.directory / "document-note.gt.json"
        gt.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        report = self.report(gt, fixture("perfect.run.json"))
        self.assertEqual(
            report["gt"]["document"]["note"],
            "vector-derived labels, reviewed by hand",
        )
        self.assertEqual(report["gt"]["document"]["family"], "synthetic-form")

    def test_label_accuracy_counts_matched_label_without_claim(self):
        run = read_json(fixture("perfect.run.json"))
        for prediction in run["suggestions"]:
            if prediction["id"] == "p3":
                del prediction["labelText"]
        run_path = self.directory / "unlabeled-p3.run.json"
        run_path.write_text(json.dumps(run, indent=2) + "\n", encoding="utf-8")
        report = self.report(fixture("perfect.gt.json"), run_path)
        # f3 has a GT label but is not label-required. The matched prediction
        # makes no claim, so it is a wrong label assignment for accuracy and is
        # outside the verifiable-claim denominator of normalized match.
        self.assertRate(report["labels"]["accuracy"], 2 / 3, 2, 3)
        self.assertRate(report["labels"]["normalizedMatch"], 1.0, 2, 2)
        self.assertRate(report["labels"]["exactMatch"], 1.0, 2, 2)


if __name__ == "__main__":
    unittest.main()
