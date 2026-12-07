"""Validation of the cross-form evaluator against official metrics output.

The official per-form files under ``metrics/<id>.metrics.json`` are produced
with ``tools/metrics/field_metrics.dart``. This module compares every integer
numerator and denominator the evaluator exposes with those files and with the
aggregate ``metrics-summary.json``. Floating-point presentation (the official
tool keeps full precision, the frozen baseline stores six decimals) is
reported separately and never confused with a semantic mismatch.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Mapping, Sequence

from .evaluate import METRICS, RATE_DECIMALS, metric_value


def _read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise ValueError(f"reference not found: {path}") from error
    except json.JSONDecodeError as error:
        raise ValueError(f"reference is not JSON: {path}") from error


def _get(value: Any, path: Sequence[str]) -> Any:
    for part in path:
        value = value[part]
    return value


def _fully_counts(block: Mapping[str, Any]) -> tuple[int, int]:
    if "denominator" in block:
        return int(block["count"]), int(block["denominator"])
    rate = block["rate"]
    return int(rate["numerator"]), int(rate["denominator"])


def _compare_block(form_id: str | None, ours: Mapping[str, Any],
                   reference: Mapping[str, Any], *, summary_form: bool,
                   mismatches: list[dict[str, Any]]) -> int:
    def add(name: str, ours_value: Any, ref_value: Any) -> int:
        if int(ours_value) != int(ref_value):
            mismatches.append({
                "formId": form_id,
                "path": name,
                "evaluation": int(ours_value),
                "reference": int(ref_value),
            })
        return 1

    checked = 0
    if summary_form:
        checked += add("gtFields", ours["gtFields"], reference["gtFields"])
        checked += add("predictions", ours["predictions"], reference["predictions"])
        checked += add("matched", ours["matched"], reference["matched"])
        detected = reference["detectionTypeAgnostic"]
        checked += add("detection.typeAgnostic.tp",
                       ours["detection"]["typeAgnostic"]["tp"], detected["tp"])
        checked += add("detection.typeAgnostic.fp",
                       ours["detection"]["typeAgnostic"]["fp"], detected["fp"])
        checked += add("detection.typeAgnostic.fn",
                       ours["detection"]["typeAgnostic"]["fn"], detected["fn"])
        if "detectionSameType" in reference:
            same = reference["detectionSameType"]
            checked += add("detection.sameType.tp",
                           ours["detection"]["sameType"]["tp"], same["tp"])
            checked += add("detection.sameType.fp",
                           ours["detection"]["sameType"]["fp"], same["fp"])
            checked += add("detection.sameType.fn",
                           ours["detection"]["sameType"]["fn"], same["fn"])
        for reference_key, metric_key in (
            ("labelAccuracy", "accuracy"), ("labelCoverage", "coverage"),
            ("endToEndLabelRecall", "endToEndRecall"),
            ("labelPrecision", "precision"), ("exactLabelMatch", "exactMatch"),
            ("normalizedLabelMatch", "normalizedMatch"),
        ):
            if reference_key not in reference:
                continue
            checked += add(f"labels.{metric_key}.numerator",
                           ours["labels"][metric_key]["numerator"],
                           reference[reference_key]["numerator"])
            checked += add(f"labels.{metric_key}.denominator",
                           ours["labels"][metric_key]["denominator"],
                           reference[reference_key]["denominator"])
        checked += add("types.correct", ours["types"]["correct"],
                       reference["typeAccuracy"]["numerator"])
        checked += add("types.matchedPairs", ours["types"]["matchedPairs"],
                       reference["typeAccuracy"]["denominator"])
        count, denominator = _fully_counts(reference["fullyCorrect"])
        checked += add("fullyCorrect.count", ours["fullyCorrect"]["count"], count)
        checked += add("fullyCorrect.denominator",
                       ours["fullyCorrect"]["denominator"], denominator)
        return checked

    checked += add("gtFields", ours["gtFields"],
                   _get(reference, ("matching", "gtFields")))
    checked += add("predictions", ours["predictions"],
                   _get(reference, ("predictions", "count")))
    checked += add("matched", ours["matched"],
                   _get(reference, ("matching", "matchedPairs")))
    for name in ("typeAgnostic", "sameType"):
        reference_detection = _get(reference, ("detection", name))
        for key in ("tp", "fp", "fn"):
            checked += add(f"detection.{name}.{key}",
                           ours["detection"][name][key], reference_detection[key])
    for metric_key, reference_block in (
        ("accuracy", ("labels", "accuracy")),
        ("coverage", ("labels", "coverage")),
        ("endToEndRecall", ("labels", "endToEndRecall")),
        ("precision", ("labels", "precision")),
        ("exactMatch", ("labels", "exactMatch")),
        ("normalizedMatch", ("labels", "normalizedMatch")),
    ):
        ref = _get(reference, reference_block)
        checked += add(f"labels.{metric_key}.numerator",
                       ours["labels"][metric_key]["numerator"], ref["numerator"])
        checked += add(f"labels.{metric_key}.denominator",
                       ours["labels"][metric_key]["denominator"], ref["denominator"])
    checked += add("types.correct", ours["types"]["correct"],
                   _get(reference, ("types", "correct")))
    checked += add("types.matchedPairs", ours["types"]["matchedPairs"],
                   _get(reference, ("types", "matchedPairs")))
    counted = _get(reference, ("counts", "fullyCorrect"))
    checked += add("fullyCorrect.count", ours["fullyCorrect"]["count"],
                   counted["count"])
    checked += add("fullyCorrect.denominator",
                   ours["fullyCorrect"]["denominator"], counted["denominator"])
    return checked


def _presentation(evaluation: Mapping[str, Any],
                  reference_files: Mapping[str, Any]) -> dict[str, Any]:
    rounded_values = 0
    suite_ids = 0
    notes = 0
    for form_id, block in evaluation.get("forms", {}).items():
        reference = reference_files.get(form_id)
        if not isinstance(reference, dict):
            continue
        expected_suite = f"fex-de-corpus-gt-{form_id}"
        if reference.get("suiteId") == expected_suite:
            suite_ids += 1
        document_note = _get(reference, ("gt", "document", "note"))
        if isinstance(document_note, str) and "corpus GT 1.1.0" in document_note:
            notes += 1
        for name in METRICS:
            ours = metric_value(block, name)["value"]
            reference_fraction = _metric_reference(reference, name)
            if reference_fraction is None:
                continue
            reference_value = reference_fraction["value"]
            if round(float(reference_value), RATE_DECIMALS) == ours \
                    and float(reference_value) != ours:
                rounded_values += 1
    return {
        "suiteIdConvention": {
            "count": suite_ids,
            "note": "reference per-form files use suiteId "
                    "fex-de-corpus-gt-<id>; the evaluator uses form ids.",
        },
        "rateValuePrecision": {
            "count": rounded_values,
            "note": "reference keeps full float precision; the frozen "
                    "baseline stores six decimals. Exact fractions are compared.",
        },
        "noteFields": {
            "count": notes,
            "note": "reference carries a corpus conversion note; the "
                    "evaluator states its metric definition once at top level.",
        },
    }


def _metric_reference(reference: Mapping[str, Any], name: str) -> Mapping[str, Any] | None:
    mapping = {
        "detectionTypeAgnosticPrecision": ("detection", "typeAgnostic", "precision"),
        "detectionTypeAgnosticRecall": ("detection", "typeAgnostic", "recall"),
        "detectionSameTypePrecision": ("detection", "sameType", "precision"),
        "detectionSameTypeRecall": ("detection", "sameType", "recall"),
        "labelAccuracy": ("labels", "accuracy"),
        "labelCoverage": ("labels", "coverage"),
        "endToEndLabelRecall": ("labels", "endToEndRecall"),
        "labelPrecision": ("labels", "precision"),
        "exactLabelMatch": ("labels", "exactMatch"),
        "normalizedLabelMatch": ("labels", "normalizedMatch"),
    }
    path = mapping.get(name)
    if path is None:
        return None
    try:
        value = _get(reference, path)
    except (KeyError, TypeError):
        return None
    return value if isinstance(value, dict) and "value" in value else None


def validate_against_reference(evaluation: Mapping[str, Any], *,
                               reference_metrics_dir: str | Path | None = None,
                               reference_summary: str | Path | None = None
                               ) -> dict[str, Any]:
    if reference_metrics_dir is None and reference_summary is None:
        raise ValueError("a reference metrics directory or summary is required")
    forms = evaluation.get("forms") or {}
    mismatches: list[dict[str, Any]] = []
    checked = 0
    reference_files: dict[str, Any] = {}
    checked_forms = 0

    if reference_metrics_dir is not None:
        directory = Path(reference_metrics_dir)
        if not directory.is_dir():
            raise ValueError(f"reference metrics directory not found: {directory}")
        for form_id in sorted(forms):
            path = directory / f"{form_id}.metrics.json"
            if not path.is_file():
                mismatches.append({"formId": form_id, "path": "reference.file",
                                   "evaluation": None, "reference": path.name})
                continue
            reference = _read_json(path)
            if not isinstance(reference, dict):
                mismatches.append({"formId": form_id, "path": "reference.file",
                                   "evaluation": None, "reference": "not an object"})
                continue
            reference_files[form_id] = reference
            checked_forms += 1
            checked += _compare_block(form_id, forms[form_id], reference,
                                      summary_form=False, mismatches=mismatches)

    summary_form_count = 0
    summary_family_count = 0
    if reference_summary is not None:
        summary = _read_json(Path(reference_summary))
        if not isinstance(summary, dict):
            raise ValueError("reference summary must be an object")
        by_id = {item.get("id"): item for item in summary.get("perForm", [])
                 if isinstance(item, dict)}
        for form_id in sorted(forms):
            reference = by_id.get(form_id)
            if not isinstance(reference, dict):
                mismatches.append({"formId": form_id, "path": "reference.summary.form",
                                   "evaluation": None, "reference": None})
                continue
            summary_form_count += 1
            checked += _compare_block(form_id, forms[form_id], reference,
                                      summary_form=True, mismatches=mismatches)
        for family, reference in sorted((summary.get("families") or {}).items()):
            ours = (evaluation.get("families") or {}).get(family)
            if ours is None:
                mismatches.append({"formId": family, "path": "reference.summary.family",
                                   "evaluation": None, "reference": family})
                continue
            summary_family_count += 1
            checked += _compare_block(family, ours, reference,
                                      summary_form=True, mismatches=mismatches)
        reference_all = (summary.get("allGtForms") or {})
        ours_all = evaluation.get("all") or {}
        if reference_all:
            checked += _compare_block(None, ours_all, reference_all,
                                      summary_form=True, mismatches=mismatches)

    return {
        "schemaVersion": 1,
        "kind": "fex-de-crossform-validation",
        "status": "PASS" if not mismatches else "MISMATCH",
        "checked": {
            "forms": checked_forms,
            "summaryForms": summary_form_count,
            "summaryFamilies": summary_family_count,
            "values": checked,
            "referenceMetricsFiles": len(reference_files),
        },
        "mismatches": mismatches,
        "presentationDifferences": _presentation(evaluation, reference_files),
    }
