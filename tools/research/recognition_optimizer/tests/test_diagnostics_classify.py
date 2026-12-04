"""Full unit tests for deterministic GT/prediction mismatch classification.

The tests build small run/GT fixtures in a temporary directory and pin:

* every class in ``diagnostics/classify.py`` and the deterministic evidence
  that triggers it;
* the documented primary-class priority when several classes co-occur;
* ambiguous assignments, unresolved boxes and ground-truth reference defects
  (never scored against the product);
* aggregate counts: primary vs any co-occurring class and duplicate handling;
* label-effect accounting and deterministic output.

No product prediction is used as ground truth; GT defects are reported, not
silently corrected.
"""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.diagnostics.classify import (
    CLASSES,
    KINDS,
    _PRIMARY_PRIORITY,
    _primary,
    classify,
    load_reference_extras,
)
from recognition_optimizer.textnorm.lexicon import Lexicon


def _gt_field(
    field_id: str,
    label: str | None,
    *,
    field_type: str = "text",
    page: int = 0,
    box: tuple[float, float, float, float] = (0, 0, 10, 10),
    group: str | None = None,
    verification: str = "verified",
    label_verification: str = "text-confirmed",
    label_ambiguous: bool = False,
    candidates: tuple[str, ...] | None = None,
    label_required: bool = True,
) -> dict:
    raw = {
        "id": field_id,
        "pageIndex": page,
        "rect": {"xPt": box[0], "yPt": box[1], "widthPt": box[2], "heightPt": box[3]},
        "type": field_type,
        "label": label,
        "labelRequired": label_required,
        "labelVerification": label_verification,
        "verification": verification,
        "group": group,
        "labelAmbiguous": label_ambiguous,
    }
    if candidates is not None:
        raw["labels"] = [{"text": text} for text in candidates]
    return raw


def _pred(
    pred_id: str,
    label: str | None,
    *,
    field_type: str = "text",
    page: int = 0,
    box: tuple[float, float, float, float] = (0, 0, 10, 10),
    evidence: dict | None = None,
    confidence: float = 0.9,
) -> dict:
    return {
        "id": pred_id,
        "pageIndex": page,
        "rect": {"x": box[0], "y": box[1], "width": box[2], "height": box[3]},
        "proposedType": field_type,
        "labelText": label,
        "confidence": confidence,
        "evidence": dict(evidence or {}),
    }


_PAGE = {"index": 0, "geometry": {"cropBox": {"width": 100, "height": 100}}}


class _FixtureCase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.dir = Path(self._tmp.name)
        self._count = 0

    def classify(
        self,
        gt_fields: list[dict],
        predictions: list[dict],
        *,
        pages: list[dict] | None = None,
        lexicon: Lexicon | None = None,
        iou_threshold: float = 0.5,
    ):
        self._count += 1
        gt_path = self.dir / f"gt-{self._count}.json"
        run_path = self.dir / f"run-{self._count}.json"
        gt_path.write_text(
            json.dumps(
                {
                    "schemaVersion": 3,
                    "kind": "fex-de-corpus-gt",
                    "form": {
                        "id": f"suite-{self._count}",
                        "family": "wohngeld",
                        "split": "validation",
                        "sha256": "a" * 64,
                    },
                    "pages": [{"index": 0, "widthPt": 100, "heightPt": 100}],
                    "fields": gt_fields,
                }
            ),
            encoding="utf-8",
        )
        run_path.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "suiteId": f"run-{self._count}",
                    "content": {
                        "pages": pages if pages is not None else [_PAGE],
                        "suggestions": predictions,
                    },
                    "ocrControl": {"lines": []},
                }
            ),
            encoding="utf-8",
        )
        return classify(
            run_path,
            gt_path,
            lexicon=lexicon,
            iou_threshold=iou_threshold,
        )

    def findings(self, report, *, gt_id=None, pred_id=None, kind=None):
        rows = [
            finding
            for finding in report.findings
            if (gt_id is None or finding.gt_id == gt_id)
            and (pred_id is None or finding.prediction_id == pred_id)
            and (kind is None or finding.kind == kind)
        ]
        return rows

    def one(self, report, **kwargs):
        rows = self.findings(report, **kwargs)
        self.assertEqual(len(rows), 1, rows)
        return rows[0]


class CleanMatchTest(_FixtureCase):
    def test_clean_pair_produces_no_finding(self):
        report = self.classify(
            [_gt_field("a", "Betrag")], [_pred("p", "Betrag")]
        )
        self.assertEqual(report.findings, ())
        self.assertEqual(report.matched_pairs, 1)
        self.assertEqual(report.gt_fields, 1)
        self.assertEqual(report.predictions, 1)
        self.assertEqual(report.labeled_predictions, 1)
        self.assertEqual(report.label_effect.claims, 1)
        self.assertEqual(report.label_effect.raw_exact, 1)
        self.assertEqual(report.label_effect.fold_equal, 1)
        self.assertEqual(report.label_effect.textnorm_equal, 1)
        self.assertEqual(report.label_effect.fixed_ids, ())
        self.assertEqual(report.label_effect.broken_ids, ())


class OcrTextErrorTest(_FixtureCase):
    def test_textnorm_repair_is_an_ocr_text_error(self):
        lexicon = Lexicon(words=frozenset({"weiterleistungsantrag"}))
        report = self.classify(
            [_gt_field("a", "Weiterleistungsantrag")],
            [_pred("p", "Weiterleistungs- antrag")],
            lexicon=lexicon,
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.kind, "matched")
        self.assertEqual(finding.primary_class, "ocr_text_error")
        self.assertEqual(finding.classes, ("ocr_text_error",))
        self.assertEqual(
            finding.signals["textnormRuleIds"], ["broken_hyphenation_join"]
        )
        self.assertEqual(report.label_effect.claims, 1)
        self.assertEqual(report.label_effect.fold_equal, 0)
        self.assertEqual(report.label_effect.textnorm_equal, 1)
        self.assertEqual(report.label_effect.fixed_ids, ("a",))
        self.assertEqual(
            report.label_effect.rule_counts, {"broken_hyphenation_join": 1}
        )

    def test_incomplete_caption_is_an_ocr_text_error(self):
        report = self.classify(
            [_gt_field("a", "Erhöhung der Personenzahl")],
            [_pred("p", "Erhöhung der")],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "ocr_text_error")
        self.assertEqual(finding.signals["textQuality"], "incomplete_caption")

    def test_merged_options_are_an_ocr_text_error(self):
        lexicon = Lexicon(options=frozenset({"ja", "nein"}))
        report = self.classify(
            [_gt_field("a", "ja")],
            [_pred("p", "ja nein")],
            lexicon=lexicon,
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "ocr_text_error")
        self.assertEqual(finding.signals["textQuality"], "merged_options")


class MissingAndWrongLabelTest(_FixtureCase):
    def test_missing_label(self):
        report = self.classify(
            [_gt_field("a", "Betrag")], [_pred("p", None)]
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "missing_label")
        self.assertEqual(finding.classes, ("missing_label",))
        self.assertEqual(report.labeled_predictions, 0)
        self.assertEqual(report.label_effect.claims, 0)

    def test_wrong_label(self):
        report = self.classify(
            [_gt_field("a", "Betrag")], [_pred("p", "Name")]
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "wrong_label")
        self.assertEqual(finding.classes, ("wrong_label",))

    def test_wrong_grouping_when_claim_is_a_sibling_label(self):
        gt_fields = [
            _gt_field("a", "Miete", group="g1"),
            _gt_field("b", "Nebenkosten", group="g1", box=(0, 40, 10, 10)),
        ]
        report = self.classify(gt_fields, [_pred("p", "Nebenkosten")])
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "wrong_grouping")
        self.assertEqual(finding.signals["group"], "g1")

    def test_wrong_type_only(self):
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [_pred("p", "Betrag", field_type="number")],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "wrong_type")
        self.assertEqual(finding.classes, ("wrong_type",))
        self.assertEqual(finding.signals["gtType"], "text")
        self.assertEqual(finding.signals["predictionType"], "number")


class ImageQualityTest(_FixtureCase):
    def test_low_contrast_page_evidence(self):
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [_pred("p", "Name", evidence={"contrast": "low"})],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "image_quality")
        self.assertEqual(finding.classes, ("image_quality", "wrong_label"))
        self.assertEqual(finding.signals["imageQuality"], "low_contrast_or_skew")

    def test_skewed_page_evidence(self):
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [_pred("p", "Name", evidence={"skewDegrees": 7.0})],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "image_quality")
        self.assertEqual(finding.classes, ("image_quality", "wrong_label"))

    def test_unreadable_page(self):
        pages = [{"index": 0, "unreadable": True}]
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [_pred("p", "Name")],
            pages=pages,
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "image_quality")
        self.assertEqual(finding.signals["imageQuality"], "page_unreadable")


class AmbiguousAssignmentTest(_FixtureCase):
    def test_shared_label_on_page_is_ambiguous(self):
        gt_fields = [
            _gt_field("a", "Betrag", group="a"),
            _gt_field("b", "Name", group="b", box=(0, 40, 10, 10)),
            _gt_field("c", "Name", group="c", box=(0, 60, 10, 10)),
        ]
        report = self.classify(gt_fields, [_pred("p", "Name")])
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "ambiguous_assignment")
        self.assertEqual(finding.signals["sharedLabelFieldCount"], 2)

    def test_duplicate_claim_by_unmatched_prediction(self):
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [
                _pred("p", "Betrag"),
                _pred("q", "Betrag", box=(0, 60, 10, 10)),
            ],
        )
        finding = self.one(report, pred_id="q", kind="unmatched_prediction")
        self.assertEqual(finding.primary_class, "ambiguous_assignment")
        self.assertEqual(finding.signals["assignment"], "duplicate_claim")

    def test_label_claimed_without_box(self):
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [_pred("p", "Betrag", box=(0, 60, 10, 10))],
        )
        finding = self.one(report, gt_id="a", kind="unmatched_gt")
        self.assertEqual(finding.primary_class, "ambiguous_assignment")
        self.assertEqual(
            finding.signals["assignment"], "label_claimed_without_box"
        )


class GeometryTest(_FixtureCase):
    def test_no_candidate(self):
        report = self.classify(
            [_gt_field("a", "X")],
            [_pred("p", "Y", box=(0, 40, 10, 10))],
        )
        gt_finding = self.one(report, gt_id="a", kind="unmatched_gt")
        self.assertEqual(gt_finding.primary_class, "field_geometry")
        self.assertEqual(gt_finding.signals["geometry"], "no_candidate")
        self.assertEqual(gt_finding.signals["centerDistancePt"], 40.0)
        pred_finding = self.one(report, pred_id="p", kind="unmatched_prediction")
        self.assertEqual(pred_finding.primary_class, "field_geometry")
        self.assertEqual(
            pred_finding.signals["geometry"], "spurious_prediction"
        )

    def test_near_miss_iou(self):
        report = self.classify(
            [_gt_field("a", "X")],
            [_pred("p", "Y", box=(0, 0, 10, 4))],
        )
        gt_finding = self.one(report, gt_id="a", kind="unmatched_gt")
        self.assertEqual(gt_finding.signals["geometry"], "near_miss_iou")
        pred_finding = self.one(report, pred_id="p", kind="unmatched_prediction")
        self.assertEqual(
            pred_finding.signals["geometry"], "prediction_near_miss_iou"
        )

    def test_box_offset(self):
        report = self.classify(
            [_gt_field("a", "X")],
            [_pred("p", "Y", box=(0, 12, 10, 10))],
        )
        gt_finding = self.one(report, gt_id="a", kind="unmatched_gt")
        self.assertEqual(gt_finding.signals["geometry"], "box_offset")
        self.assertEqual(gt_finding.signals["centerDistancePt"], 12.0)
        pred_finding = self.one(report, pred_id="p", kind="unmatched_prediction")
        self.assertEqual(pred_finding.signals["geometry"], "prediction_box_offset")

    def test_prediction_box_misplaced(self):
        report = self.classify(
            [_gt_field("a", "Betrag")],
            [_pred("p", "Betrag", box=(0, 40, 10, 10))],
        )
        pred_finding = self.one(report, pred_id="p", kind="unmatched_prediction")
        self.assertEqual(pred_finding.primary_class, "field_geometry")
        self.assertEqual(pred_finding.signals["geometry"], "box_misplaced")


class GroundTruthDefectTest(_FixtureCase):
    def test_missing_reference_label_is_a_product_label_error(self):
        report = self.classify(
            [_gt_field("a", None)], [_pred("p", "Betrag")]
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "wrong_label")
        self.assertIn("wrong_label", finding.classes)
        self.assertNotIn("gt_reference_defect", finding.classes)
        self.assertEqual(finding.signals["reference"], "label_missing")
        self.assertEqual(report.reference_quality["missingLabels"], 1)

    def test_unverified_reference_on_matched_pair_is_not_a_defect(self):
        report = self.classify(
            [_gt_field("a", "Betrag", verification="unverified")],
            [_pred("p", "Name")],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "wrong_label")
        self.assertIn("wrong_label", finding.classes)
        self.assertNotIn("gt_reference_defect", finding.classes)
        self.assertEqual(finding.signals["referenceVerification"], "unverified")

    def test_unverified_matching_label_produces_no_finding(self):
        report = self.classify(
            [_gt_field("a", "Betrag", verification="unverified")],
            [_pred("p", "Betrag")],
        )
        self.assertEqual(report.findings, ())

    def test_fragment_span_is_not_an_alternate_candidate(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "gt.json"
            path.write_text(
                json.dumps(
                    {
                        "fields": [
                            {
                                "id": "a",
                                "label": "Geburtsdatum,\nGeburtsort",
                                "labelAmbiguous": True,
                                "verification": "widget-rect+text-confirmed",
                                "labels": [
                                    {
                                        "text": "Geburtsdatum,\nGeburtsort",
                                        "spans": [
                                            {"text": "Geburtsdatum,"},
                                            {"text": "Geburtsort"},
                                        ],
                                    }
                                ],
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            extras = load_reference_extras(path)
        self.assertEqual(
            extras["a"].candidate_labels, ("Geburtsdatum,\nGeburtsort",)
        )

    def test_alternate_candidate_is_a_reference_defect(self):
        report = self.classify(
            [
                _gt_field(
                    "a",
                    "Miete",
                    label_ambiguous=True,
                    candidates=("Miete", "Mietzuschuss"),
                )
            ],
            [_pred("p", "Mietzuschuss")],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "gt_reference_defect")
        self.assertIn("wrong_label", finding.classes)
        self.assertEqual(finding.signals["reference"], "alternate_candidate")

    def test_truncated_gt_label_with_complete_candidate_is_reference_defect(self):
        report = self.classify(
            [
                _gt_field(
                    "a",
                    "Staatsange-",
                    label_ambiguous=True,
                    candidates=("Staatsange-", "Staatsangeh\u00f6rigkeit"),
                )
            ],
            [_pred("p", "Staatsangeh\u00f6rigkeit")],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "gt_reference_defect")
        self.assertIn("wrong_label", finding.classes)

    def test_unverified_reference_on_unmatched_gt_is_geometry(self):
        report = self.classify(
            [_gt_field("a", "Betrag", verification="unverified")], []
        )
        finding = self.one(report, gt_id="a", kind="unmatched_gt")
        self.assertEqual(finding.primary_class, "field_geometry")
        self.assertNotIn("gt_reference_defect", finding.classes)
        self.assertEqual(finding.signals["geometry"], "no_candidate")

    def test_unverified_reference_does_not_outrank_image_quality(self):
        report = self.classify(
            [_gt_field("a", "Betrag", verification="unverified")],
            [_pred("p", "Name", evidence={"contrast": "low"})],
        )
        finding = self.one(report, gt_id="a")
        self.assertEqual(finding.primary_class, "image_quality")
        self.assertIn("image_quality", finding.classes)
        self.assertNotIn("gt_reference_defect", finding.classes)


class PrimaryPriorityTest(_FixtureCase):
    def test_every_class_is_primary_on_its_own(self):
        for name in CLASSES:
            with self.subTest(name=name):
                self.assertEqual(_primary([name]), name)

    def test_documented_priority_order_wins(self):
        for index, earlier in enumerate(_PRIMARY_PRIORITY):
            for later in _PRIMARY_PRIORITY[index + 1 :]:
                with self.subTest(earlier=earlier, later=later):
                    self.assertEqual(_primary([later, earlier]), earlier)

    def test_unknown_class_falls_back_to_wrong_label(self):
        self.assertEqual(_primary(["not_a_class"]), "wrong_label")


class CountsTest(_FixtureCase):
    def test_primary_and_any_co_occurring_counts(self):
        gt_fields = [
            _gt_field("a", "Betrag"),
            _gt_field("b", "Datum", box=(20, 0, 10, 10)),
            _gt_field("c", "Ort", page=1, box=(40, 0, 10, 10)),
        ]
        predictions = [
            _pred("p", "Name", field_type="number"),
            _pred("q", "Datum", field_type="number", box=(20, 0, 10, 10)),
            _pred(
                "r",
                "Ort",
                field_type="number",
                page=1,
                box=(40, 0, 10, 10),
                evidence={"contrast": "low"},
            ),
        ]
        pages = [
            _PAGE,
            {"index": 1, "geometry": {"cropBox": {"width": 100, "height": 100}}},
        ]
        report = self.classify(gt_fields, predictions, pages=pages)
        counts = report.counts()
        self.assertEqual(counts["total"], 3)
        self.assertEqual(counts["byPrimary"]["wrong_label"], 1)
        self.assertEqual(counts["byPrimary"]["wrong_type"], 1)
        self.assertEqual(counts["byPrimary"]["image_quality"], 1)
        self.assertEqual(counts["byClassAny"]["wrong_label"], 1)
        self.assertEqual(counts["byClassAny"]["wrong_type"], 3)
        self.assertEqual(counts["byClassAny"]["image_quality"], 1)
        self.assertEqual(counts["byKind"]["matched"], 3)
        self.assertEqual(counts["matchedPairsWithMismatch"], 3)
        self.assertEqual(sum(counts["byPrimary"].values()), counts["total"])
        self.assertEqual(sum(counts["byKind"].values()), counts["total"])
        self.assertEqual(set(counts["byPrimary"]), set(CLASSES))
        self.assertEqual(set(counts["byClassAny"]), set(CLASSES))
        self.assertEqual(set(counts["byKind"]), set(KINDS))


class LabelEffectTest(_FixtureCase):
    def test_claims_and_comparison_levels(self):
        report = self.classify(
            [
                _gt_field("a", "Betrag"),
                _gt_field("b", "Datum", box=(20, 0, 10, 10)),
                _gt_field("c", None, box=(40, 0, 10, 10)),
            ],
            [
                _pred("p", "Betrag"),
                _pred("q", "Datum", box=(20, 0, 10, 10)),
                _pred("r", "X", box=(40, 0, 10, 10)),
            ],
        )
        effect = report.label_effect
        self.assertEqual(effect.claims, 2)
        self.assertEqual(effect.raw_exact, 2)
        self.assertEqual(effect.fold_equal, 2)
        self.assertEqual(effect.textnorm_equal, 2)
        self.assertEqual(effect.fixed_ids, ())
        self.assertEqual(effect.broken_ids, ())

    def test_fixed_ids_and_rule_counts_only_count_label_mismatches(self):
        lexicon = Lexicon(words=frozenset({"weiterleistungsantrag"}))
        report = self.classify(
            [
                _gt_field("a", "Weiterleistungsantrag"),
                _gt_field("b", "Betrag", box=(20, 0, 10, 10)),
            ],
            [
                _pred("p", "Weiterleistungs- antrag"),
                _pred("q", "Betrag", box=(20, 0, 10, 10)),
            ],
            lexicon=lexicon,
        )
        effect = report.label_effect
        self.assertEqual(effect.claims, 2)
        self.assertEqual(effect.fixed_ids, ("a",))
        self.assertEqual(
            effect.rule_counts, {"broken_hyphenation_join": 1}
        )
        self.assertEqual(effect.broken_ids, ())


class ReferenceQualityTest(_FixtureCase):
    def test_reference_quality_counts(self):
        gt_fields = [
            _gt_field("a", "Betrag"),
            _gt_field("b", None, box=(20, 0, 10, 10)),
            _gt_field(
                "c",
                "Datum",
                box=(40, 0, 10, 10),
                label_ambiguous=True,
                verification="unverified",
            ),
            _gt_field(
                "d", "Ort", box=(60, 0, 10, 10), label_required=False
            ),
        ]
        report = self.classify(gt_fields, [_pred("p", "Betrag")])
        quality = report.reference_quality
        self.assertEqual(quality["gtFields"], 4)
        self.assertEqual(quality["missingLabels"], 1)
        self.assertEqual(quality["ambiguousLabels"], 1)
        self.assertEqual(quality["unverifiedFields"], 1)
        self.assertEqual(quality["labelRequired"], 3)


class DeterminismAndShapeTest(_FixtureCase):
    def test_report_dict_is_stable_and_json_serializable(self):
        report = self.classify(
            [_gt_field("a", "Betrag")], [_pred("p", "Name")]
        )
        first = report.to_dict()
        json.dumps(first)
        # Reuse the same suite id so only derived output is compared.
        self._count = 0
        second = self.classify(
            [_gt_field("a", "Betrag")], [_pred("p", "Name")]
        ).to_dict()
        self.assertEqual(first, second)
        for key in (
            "schemaVersion",
            "kind",
            "inputs",
            "matching",
            "mismatches",
            "labelEffect",
            "referenceQuality",
            "findings",
        ):
            self.assertIn(key, first)
        self.assertEqual(first["kind"], "recognition-optimizer-diagnostics")
        self.assertEqual(first["mismatches"]["total"], 1)

    def test_findings_are_sorted_by_kind_page_and_ids(self):
        report = self.classify(
            [
                _gt_field("b", "X", box=(20, 0, 10, 10)),
                _gt_field("a", "Betrag"),
            ],
            [
                _pred("q", "Y", box=(20, 40, 10, 10)),
                _pred("p", "Name"),
            ],
        )
        keys = [
            (f.kind, f.page_index, f.gt_id or "", f.prediction_id or "")
            for f in report.findings
        ]
        self.assertEqual(keys, sorted(keys))

    def test_report_never_contains_raw_document_text(self):
        report = self.classify(
            [_gt_field("a", "Betrag")], [_pred("p", "Name")]
        )
        blob = json.dumps(report.to_dict(), ensure_ascii=False)
        self.assertNotIn("Betrag", blob)
        self.assertNotIn("Name", blob)


class ReferenceExtrasTest(_FixtureCase):
    def test_complete_label_texts_become_candidates(self):
        path = self.dir / "gt-extras.json"
        path.write_text(
            json.dumps(
                {
                    "fields": [
                        {
                            "id": "a",
                            "labelAmbiguous": True,
                            "labelVerification": "ambiguous",
                            "verification": "verified",
                            "labels": [
                                {"text": "Miete"},
                                {"spans": [{"text": "Mietzuschuss"}, {"text": "Miete"}]},
                            ],
                        }
                    ]
                }
            ),
            encoding="utf-8",
        )
        extras = load_reference_extras(path)
        extra = extras["a"]
        self.assertTrue(extra.label_ambiguous)
        self.assertEqual(extra.label_verification, "ambiguous")
        self.assertEqual(extra.verification, "verified")
        self.assertEqual(extra.candidate_labels, ("Miete",))

    def test_empty_extras_file_returns_empty_map(self):
        path = self.dir / "gt-empty.json"
        path.write_text('{"fields": []}', encoding="utf-8")
        self.assertEqual(load_reference_extras(path), {})


if __name__ == "__main__":
    unittest.main()
