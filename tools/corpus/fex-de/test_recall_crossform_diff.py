#!/usr/bin/env python3
"""Unit tests for the recall cross-form structural diff (no device)."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

import recall_crossform_diff as diff


def suggestion(
    suggestion_id: str,
    page: int,
    x: float,
    y: float,
    width: float,
    height: float,
    field_type: str = "text",
    label: str | None = None,
) -> dict:
    return {
        "id": suggestion_id,
        "pageIndex": page,
        "rect": {"x": x, "y": y, "width": width, "height": height},
        "proposedType": field_type,
        "confidence": 0.75,
        "labelText": label,
        "evidence": {"cues": ["box"]},
    }


def record(suggestions: list[dict], pages: int = 1, page_height: float = 800.0) -> dict:
    return {
        "content": {
            "pages": [
                {
                    "index": index,
                    "geometry": {
                        "mediaBox": {"width": 600.0, "height": page_height},
                        "rotation": 0,
                    },
                }
                for index in range(pages)
            ],
            "suggestions": suggestions,
        }
    }


def write_run(root: Path, form_id: str, rec: dict, pages: int) -> None:
    forms = root / "forms"
    forms.mkdir(parents=True)
    (forms / f"{form_id}.json").write_text(json.dumps(rec), encoding="utf-8")
    (root / "staged-manifest.json").write_text(
        json.dumps(
            {
                "forms": [
                    {
                        "id": form_id,
                        "family": "bafoeg",
                        "split": "development",
                        "pageCount": pages,
                        "localPath": f"{form_id}.pdf",
                    }
                ]
            }
        ),
        encoding="utf-8",
    )


class GeometryTests(unittest.TestCase):
    def test_iou_and_containment(self) -> None:
        a = {"x": 0, "y": 0, "width": 10, "height": 10}
        self.assertAlmostEqual(diff.iou(a, a), 1.0)
        self.assertAlmostEqual(diff.containment(a, a), 1.0)
        inner = {"x": 1, "y": 1, "width": 2, "height": 2}
        self.assertAlmostEqual(diff.containment(inner, a), 1.0)
        self.assertLess(diff.iou(inner, a), 0.1)


class CompareTests(unittest.TestCase):
    def test_append_only_addition_and_unlabeled_flag(self) -> None:
        baseline = [suggestion("s_p0_0001", 0, 10, 10, 100, 20, label="Name")]
        candidate = baseline + [
            suggestion("s_p0_0002", 0, 10, 40, 100, 12, label="Vorname"),
            suggestion("s_p0_0003", 0, 10, 80, 100, 12, label=None),
        ]
        form = {
            "id": "form-a",
            "family": "bafoeg",
            "split": "development",
            "pageCount": 1,
            "localPath": "form-a.pdf",
        }
        result = diff.compare_form(form, record(baseline), record(candidate), None)
        self.assertTrue(result["appendOnly"])
        self.assertEqual(result["additions"], 2)
        self.assertEqual(result["labeledAdditions"], 1)
        self.assertEqual(result["removed"], [])
        flags = {row["id"]: row["flags"] for row in result["flaggedAdditions"]}
        self.assertIn("unlabeled", flags["s_p0_0003"])
        self.assertNotIn("s_p0_0002", flags)

    def test_changed_or_removed_baseline_is_not_append_only(self) -> None:
        baseline = [suggestion("s_p0_0001", 0, 10, 10, 100, 20, label="Name")]
        altered = [suggestion("s_p0_0001", 0, 10, 10, 100, 21, label="Name")]
        form = {
            "id": "form-a",
            "family": "bafoeg",
            "split": "development",
            "pageCount": 1,
            "localPath": "form-a.pdf",
        }
        result = diff.compare_form(form, record(baseline), record(altered), None)
        self.assertFalse(result["appendOnly"])
        self.assertEqual(result["removed"], ["s_p0_0001"])
        self.assertEqual(result["additions"], 1)

    def test_geometry_match_absorbs_id_shift_from_insertion_above(self) -> None:
        baseline = [
            suggestion("s_p0_0001", 0, 10, 100, 100, 20, label="Name"),
            suggestion("s_p0_0002", 0, 10, 140, 100, 20, label="Vorname"),
        ]
        candidate = [
            suggestion("s_p0_0001", 0, 10, 10, 100, 20, label="Foerdernummer"),
            suggestion("s_p0_0002", 0, 10, 100, 100, 20, label="Name"),
            suggestion("s_p0_0003", 0, 10, 140, 100, 20, label="Vorname"),
        ]
        form = {
            "id": "form-a",
            "family": "bafoeg",
            "split": "development",
            "pageCount": 1,
            "localPath": "form-a.pdf",
        }
        result = diff.compare_form(form, record(baseline), record(candidate), None)
        self.assertTrue(result["appendOnly"])
        self.assertEqual(result["additions"], 1)
        self.assertEqual(result["removed"], [])
        self.assertEqual(result["changed"], [])
        self.assertEqual(result["idChanges"], 2)
        self.assertEqual(result["idChangeSamples"][0]["baselineId"], "s_p0_0001")

    def test_duplicate_and_checkbox_containment(self) -> None:
        baseline = [
            suggestion("s_p0_0001", 0, 10, 10, 100, 20, label="Name"),
            suggestion("s_p0_0002", 0, 10, 60, 8, 8, field_type="checkbox"),
        ]
        candidate = baseline + [
            suggestion("s_p0_0003", 0, 10, 10, 100, 20, label="Name"),
            suggestion("s_p0_0004", 0, 7, 57, 20, 20, label="Feld"),
        ]
        form = {
            "id": "form-a",
            "family": "bafoeg",
            "split": "development",
            "pageCount": 1,
            "localPath": "form-a.pdf",
        }
        result = diff.compare_form(form, record(baseline), record(candidate), None)
        flags = {row["id"]: row["flags"] for row in result["flaggedAdditions"]}
        self.assertIn("overlaps-existing", flags["s_p0_0003"])
        self.assertIn("contains-checkbox", flags["s_p0_0004"])

    def test_printed_text_and_caption_assessment(self) -> None:
        baseline = [suggestion("s_p0_0001", 0, 10, 10, 100, 20, label="Name")]
        candidate = baseline + [
            suggestion("s_p0_0002", 0, 10, 100, 100, 12, label="Vorname")
        ]
        words = [
            {"text": "Vorname", "x0": 10, "x1": 60, "y0": 90, "y1": 96},
            {"text": "Bitte", "x0": 12, "x1": 40, "y0": 103, "y1": 110},
        ]
        form = {
            "id": "form-a",
            "family": "bafoeg",
            "split": "development",
            "pageCount": 1,
            "localPath": "form-a.pdf",
        }
        result = diff.compare_form(form, record(baseline), record(candidate), None)
        self.assertEqual(result["additions"], 1)
        # The private helper is exercised with the synthetic word boxes above.
        assessed = diff.structural_flags(candidate[1], [candidate[1]], baseline, words)
        self.assertEqual(assessed["nearestCaption"], "Vorname")
        self.assertIn("Bitte", assessed["printedTextInside"])
        self.assertEqual(assessed["labelTokenOverlapWithCaption"], 1.0)
        self.assertIn("printed-text-inside", assessed["flags"])

        borrowed = suggestion("s_p0_0002", 0, 10, 100, 100, 12, label="Geburtsdatum")
        assessed_borrowed = diff.structural_flags(borrowed, [borrowed], baseline, words)
        self.assertIn("label-not-local", assessed_borrowed["flags"])

        below_words = [
            {"text": "Foerderungsnummer", "x0": 10, "x1": 90, "y0": 120, "y1": 126},
            {"text": "(falls", "x0": 92, "x1": 110, "y0": 120, "y1": 126},
            {"text": "vorhanden)", "x0": 112, "x1": 150, "y0": 120, "y1": 126},
        ]
        below = suggestion(
            "s_p0_0002", 0, 10, 100, 100, 12,
            label="Foerderungsnummer (falls vorhanden)",
        )
        assessed_below = diff.structural_flags(below, [below], baseline, below_words)
        self.assertTrue(assessed_below["labelLocal"])
        self.assertNotIn("label-not-local", assessed_below["flags"])
        self.assertEqual(assessed_below["nearestCaptionSide"], "below")


def gt_field(field_id: str, page: int, x: float, y: float, width: float, height: float, field_type: str = "text", label: str | None = None) -> dict:
    return {
        "id": field_id,
        "pageIndex": page,
        "rect": {"xPt": x, "yPt": y, "widthPt": width, "heightPt": height},
        "type": field_type,
        "label": label,
        "labelRequired": label is not None,
    }


class GroundTruthTests(unittest.TestCase):
    def test_metrics_and_addition_classification(self) -> None:
        gt = {
            "fields": [
                gt_field("g1", 0, 10, 10, 100, 20, label="Name"),
                gt_field("g2", 0, 10, 100, 100, 20, field_type="checkbox", label="Ja"),
            ]
        }
        baseline = [suggestion("s_p0_0001", 0, 10, 10, 100, 20, label="Name")]
        candidate = baseline + [
            suggestion("s_p0_0002", 0, 10, 100, 100, 20, field_type="checkbox", label="Ja"),
            suggestion("s_p0_0003", 0, 300, 300, 100, 12, label="Frei"),
        ]
        form = {
            "id": "form-a",
            "family": "bafoeg",
            "split": "development",
            "pageCount": 1,
            "localPath": "form-a.pdf",
        }
        result = diff.compare_form(
            form, record(baseline), record(candidate), None, gt
        )
        baseline_score = result["groundTruth"]["baseline"]
        self.assertEqual(baseline_score["truePositive"], 1)
        self.assertEqual(baseline_score["falseNegative"], 1)
        self.assertEqual(baseline_score["labelAccuracy"], 1.0)
        candidate_score = result["groundTruth"]["candidate"]
        self.assertEqual(candidate_score["truePositive"], 2)
        self.assertEqual(candidate_score["falsePositive"], 1)
        additions = result["groundTruth"]["additions"]
        self.assertEqual(additions["trueNew"], 1)
        self.assertEqual(additions["falseAddition"], 1)
        self.assertEqual(additions["trueNewTypeCorrect"], 1)
        self.assertEqual(additions["trueNewLabelCorrect"], 1)
        self.assertEqual(additions["falseDetails"][0]["id"], "s_p0_0003")

    def test_missing_ground_truth_yields_none(self) -> None:
        self.assertIsNone(diff.load_gt(Path("/nonexistent"), "development", "form-a"))


class ManifestTests(unittest.TestCase):
    def test_different_form_sets_are_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            off = root / "off"
            on = root / "on"
            write_run(off, "form-a", record([]), 1)
            write_run(on, "form-b", record([]), 1)
            args = type(
                "Args",
                (),
                {"baseline": str(off), "candidate": str(on), "corpus_root": None},
            )()
            with self.assertRaises(SystemExit):
                diff.run(args)


if __name__ == "__main__":
    unittest.main()
