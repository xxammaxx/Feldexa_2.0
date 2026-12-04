"""Deterministic classification of GT/prediction mismatches.

Matching is the same type-agnostic greedy IoU assignment used by the product
metrics. Each mismatch gets one primary class from a closed list plus every
additional class that the deterministic evidence supports:

``ocr_text_error``, ``field_geometry``, ``missing_label``, ``wrong_label``,
``wrong_grouping``, ``wrong_type``, ``image_quality``,
``ambiguous_assignment``, ``gt_reference_defect``.

Evidence is geometric and symbolic only: rectangles, IoU, type, normalized
text and the reference flags. Product predictions are never treated as ground
truth. A ground-truth field with an unverified rectangle or a missing label is
reported as a reference limitation (``referenceQuality`` and a signal), never as
a wrong reference value; only a complete alternate candidate or a provably
wrong GT value is ``gt_reference_defect``.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Mapping

from ..io import load_corpus_gt, load_run
from ..schema import GtField, Suggestion, exact_label, match_by_iou
from ..textnorm.lexicon import Lexicon
from ..textnorm.rules import fold_for_comparison, normalize_text


CLASSES: tuple[str, ...] = (
    "ocr_text_error",
    "field_geometry",
    "missing_label",
    "wrong_label",
    "wrong_grouping",
    "wrong_type",
    "image_quality",
    "ambiguous_assignment",
    "gt_reference_defect",
)

_PRIMARY_PRIORITY: tuple[str, ...] = (
    "gt_reference_defect",
    "image_quality",
    "missing_label",
    "ocr_text_error",
    "wrong_grouping",
    "ambiguous_assignment",
    "wrong_label",
    "wrong_type",
    "field_geometry",
)

KINDS: tuple[str, ...] = (
    "matched",
    "unmatched_gt",
    "unmatched_prediction",
)


@dataclass(frozen=True)
class ReferenceExtra:
    label_ambiguous: bool
    label_verification: str
    verification: str
    candidate_labels: tuple[str, ...]


@dataclass(frozen=True)
class Finding:
    """One classified mismatch. It carries no document text."""

    kind: str
    primary_class: str
    classes: tuple[str, ...]
    gt_id: str | None
    prediction_id: str | None
    page_index: int
    signals: Mapping[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {
            "kind": self.kind,
            "primaryClass": self.primary_class,
            "classes": list(self.classes),
            "gtId": self.gt_id,
            "predictionId": self.prediction_id,
            "pageIndex": self.page_index,
            "signals": dict(sorted(self.signals.items())),
        }


@dataclass(frozen=True)
class LabelEffect:
    claims: int
    raw_exact: int
    fold_equal: int
    textnorm_equal: int
    fixed_ids: tuple[str, ...]
    broken_ids: tuple[str, ...]
    rule_counts: Mapping[str, int]

    def to_dict(self) -> dict[str, Any]:
        return {
            "claims": self.claims,
            "rawExact": self.raw_exact,
            "foldEqual": self.fold_equal,
            "textnormEqual": self.textnorm_equal,
            "fixedIds": list(self.fixed_ids),
            "brokenIds": list(self.broken_ids),
            "ruleCounts": dict(sorted(self.rule_counts.items())),
        }


@dataclass(frozen=True)
class DiagnosticsReport:
    run_suite_id: str
    gt_suite_id: str
    gt_family: str
    gt_split: str
    source_sha256: str
    iou_threshold: float
    gt_fields: int
    predictions: int
    labeled_predictions: int
    matched_pairs: int
    label_effect: LabelEffect
    reference_quality: Mapping[str, int]
    findings: tuple[Finding, ...]

    def counts(self) -> dict[str, Any]:
        by_primary = {name: 0 for name in CLASSES}
        by_any = {name: 0 for name in CLASSES}
        by_kind = {name: 0 for name in KINDS}
        for finding in self.findings:
            by_primary[finding.primary_class] = by_primary.get(finding.primary_class, 0) + 1
            for name in finding.classes:
                by_any[name] = by_any.get(name, 0) + 1
            by_kind[finding.kind] = by_kind.get(finding.kind, 0) + 1
        matched_with_mismatch = sum(1 for f in self.findings if f.kind == "matched")
        return {
            "total": len(self.findings),
            "byPrimary": by_primary,
            "byClassAny": by_any,
            "byKind": by_kind,
            "matchedPairsWithMismatch": matched_with_mismatch,
        }

    def to_dict(self) -> dict[str, Any]:
        return {
            "schemaVersion": 1,
            "kind": "recognition-optimizer-diagnostics",
            "inputs": {
                "runSuiteId": self.run_suite_id,
                "gtSuiteId": self.gt_suite_id,
                "gtFamily": self.gt_family,
                "gtSplit": self.gt_split,
                "sourceSha256": self.source_sha256,
            },
            "matching": {
                "iouThreshold": self.iou_threshold,
                "gtFields": self.gt_fields,
                "predictions": self.predictions,
                "labeledPredictions": self.labeled_predictions,
                "matchedPairs": self.matched_pairs,
            },
            "mismatches": self.counts(),
            "labelEffect": self.label_effect.to_dict(),
            "referenceQuality": dict(sorted(self.reference_quality.items())),
            "findings": [finding.to_dict() for finding in self.findings],
        }


def load_reference_extras(path: str | Path) -> dict[str, ReferenceExtra]:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    extras: dict[str, ReferenceExtra] = {}
    for raw in data.get("fields", []):
        texts: set[str] = set()
        for label in raw.get("labels") or []:
            # Only complete candidate labels count. A span is often a
            # first/last-line fragment and must not become an "alternate
            # candidate" that hides a product label error.
            if label.get("text"):
                texts.add(str(label["text"]))
        extras[str(raw["id"])] = ReferenceExtra(
            label_ambiguous=bool(raw.get("labelAmbiguous", False)),
            label_verification=str(raw.get("labelVerification", "none")),
            verification=str(raw.get("verification", "unverified")),
            candidate_labels=tuple(sorted(texts)),
        )
    return extras


def _page_quality(run_raw: Mapping[str, Any]) -> dict[int, str]:
    """Page-level image-quality evidence available in the run envelope."""
    quality: dict[int, str] = {}
    content = run_raw.get("content") or {}
    for page in content.get("pages", []) or []:
        index = int(page.get("index", 0))
        if page.get("unreadable") or page.get("analysis") not in (None, "complete"):
            quality[index] = "page_unreadable"
    for raw in content.get("suggestions", []) or []:
        index = int(raw.get("pageIndex", 0))
        evidence = raw.get("evidence") or {}
        contrast = str(evidence.get("contrast", "normal"))
        skew = abs(float(evidence.get("skewDegrees", 0.0) or 0.0))
        if contrast in {"low", "very_low"} or skew > 5.0:
            quality.setdefault(index, "low_contrast_or_skew")
    return quality


def _best_prediction(
    gt: GtField, predictions: Iterable[Suggestion]
) -> tuple[Suggestion | None, float, float]:
    best: tuple[Suggestion | None, float, float] = (None, 0.0, float("inf"))
    for pred in predictions:
        if pred.page_index != gt.page_index:
            continue
        iou = gt.box.iou(pred.box)
        distance = gt.box.center_distance(pred.box)
        if (iou, -distance) > (best[1], -best[2]):
            best = (pred, iou, distance)
    return best


def _best_gt(
    pred: Suggestion, fields: Iterable[GtField]
) -> tuple[GtField | None, float, float]:
    best: tuple[GtField | None, float, float] = (None, 0.0, float("inf"))
    for gt in fields:
        if gt.page_index != pred.page_index:
            continue
        iou = gt.box.iou(pred.box)
        distance = gt.box.center_distance(pred.box)
        if (iou, -distance) > (best[1], -best[2]):
            best = (gt, iou, distance)
    return best


def _primary(classes: list[str]) -> str:
    for name in _PRIMARY_PRIORITY:
        if name in classes:
            return name
    return "wrong_label"


def _claim_tokens(folded: str) -> tuple[str, ...]:
    return tuple(folded.split())


def _label_classes(
    gt: GtField,
    pred: Suggestion,
    extra: ReferenceExtra,
    *,
    lexicon: Lexicon,
    page_label_fields: Mapping[str, tuple[str, ...]],
    sibling_labels: Mapping[str, tuple[str, ...]],
) -> tuple[list[str], dict[str, Any]]:
    classes: list[str] = []
    signals: dict[str, Any] = {}
    claim = pred.label_text
    claim_fold = fold_for_comparison(claim)
    gt_fold = fold_for_comparison(gt.label)
    option_tokens = {fold_for_comparison(option) for option in lexicon.options}

    if gt.label is None:
        if claim_fold:
            # No GT label is a reference limitation, not a provably wrong GT
            # value. The product claim is unsupported, so it is a product
            # label error.
            classes.append("wrong_label")
            signals["reference"] = "label_missing"
        return classes, signals

    if not claim_fold:
        classes.append("missing_label")
        return classes, signals

    if claim_fold == gt_fold:
        return classes, signals

    normalized = normalize_text(claim, lexicon=lexicon)
    textnorm_fold = fold_for_comparison(normalized.normalized_text)
    reference_norm = normalize_text(gt.label, lexicon=lexicon)
    reference_fold = fold_for_comparison(reference_norm.normalized_text)
    if textnorm_fold == reference_fold:
        classes.append("ocr_text_error")
        signals["textnormRuleIds"] = list(normalized.rule_ids)
    elif gt_fold.startswith(claim_fold + " "):
        classes.append("ocr_text_error")
        signals["textQuality"] = "incomplete_caption"
    elif claim_fold.startswith(gt_fold + " "):
        extra_tokens = _claim_tokens(claim_fold[len(gt_fold) :].strip())
        if extra_tokens and all(token in option_tokens for token in extra_tokens):
            classes.append("ocr_text_error")
            signals["textQuality"] = "merged_options"
        else:
            classes.append("wrong_label")
    elif claim_fold in sibling_labels.get(gt.group or "", ()):
        classes.append("wrong_grouping")
        signals["group"] = gt.group
    elif (
        len(page_label_fields.get(claim_fold, ())) >= 2
        and claim_fold not in option_tokens
    ):
        classes.append("ambiguous_assignment")
        signals["sharedLabelFieldCount"] = len(page_label_fields[claim_fold])
    else:
        classes.append("wrong_label")

    if (
        extra.label_ambiguous
        and claim_fold
        and claim_fold != gt_fold
        and claim_fold in {fold_for_comparison(text) for text in extra.candidate_labels}
        and claim_fold not in gt_fold
        and gt_fold not in claim_fold
    ):
        classes.append("gt_reference_defect")
        signals["reference"] = "alternate_candidate"

    if extra.verification == "unverified":
        # A verification status is not a wrong reference value.
        signals["referenceVerification"] = "unverified"
    return classes, signals


def classify(
    run_path: str | Path,
    gt_path: str | Path,
    *,
    lexicon: Lexicon | None = None,
    iou_threshold: float = 0.5,
) -> DiagnosticsReport:
    lex = lexicon if lexicon is not None else Lexicon.empty()
    run_raw = json.loads(Path(run_path).read_text(encoding="utf-8"))
    run = load_run(run_path)
    gt = load_corpus_gt(gt_path)
    extras = load_reference_extras(gt_path)
    quality = _page_quality(run_raw)

    page_label_fields: dict[str, tuple[str, ...]] = {}
    for field in gt.fields:
        if not field.label:
            continue
        folded = fold_for_comparison(field.label)
        if not folded:
            continue
        page_label_fields[folded] = page_label_fields.get(folded, ()) + (field.id,)

    group_labels: dict[str, set[str]] = {}
    for field in gt.fields:
        if field.label and field.group:
            group_labels.setdefault(field.group, set()).add(
                fold_for_comparison(field.label)
            )

    pairs = match_by_iou(gt.fields, run.suggestions, iou_threshold)
    matched_gt = {gi for gi, _, _ in pairs}
    matched_pred = {pi for _, pi, _ in pairs}

    findings: list[Finding] = []
    claims = 0
    raw_exact = 0
    fold_equal = 0
    textnorm_equal = 0
    fixed_ids: list[str] = []
    broken_ids: list[str] = []
    rule_counts: dict[str, int] = {}

    for gi, pi, iou in pairs:
        field = gt.fields[gi]
        pred = run.suggestions[pi]
        extra = extras.get(field.id, ReferenceExtra(False, "none", "unverified", ()))
        claim = pred.label_text
        claim_fold = fold_for_comparison(claim)
        gt_fold = fold_for_comparison(field.label)

        if field.label and claim_fold:
            claims += 1
            normalized = normalize_text(claim, lexicon=lex)
            reference_norm = normalize_text(field.label, lexicon=lex)
            textnorm_fold = fold_for_comparison(normalized.normalized_text)
            reference_fold = fold_for_comparison(reference_norm.normalized_text)
            if exact_label(claim) == exact_label(field.label):
                raw_exact += 1
            if claim_fold == gt_fold:
                fold_equal += 1
            if textnorm_fold == reference_fold:
                textnorm_equal += 1
            if textnorm_fold == reference_fold and claim_fold != gt_fold:
                fixed_ids.append(field.id)
            if claim_fold == gt_fold and textnorm_fold != reference_fold:
                broken_ids.append(field.id)
            if claim_fold != gt_fold:
                for rule_id in normalized.rule_ids:
                    rule_counts[rule_id] = rule_counts.get(rule_id, 0) + 1

        label_bad = bool(field.label) and claim_fold != gt_fold
        type_bad = field.field_type != pred.field_type
        unverifiable_claim = field.label is None and bool(claim_fold)
        if not (label_bad or type_bad or unverifiable_claim):
            continue

        if field.label and claim_fold == gt_fold:
            classes: list[str] = []
            signals: dict[str, Any] = {}
        else:
            classes, signals = _label_classes(
                field,
                pred,
                extra,
                lexicon=lex,
                page_label_fields=page_label_fields,
                sibling_labels={
                    group: tuple(sorted(labels))
                    for group, labels in group_labels.items()
                },
            )
        if type_bad:
            classes.append("wrong_type")
            signals["gtType"] = field.field_type
            signals["predictionType"] = pred.field_type
        if field.label is None and bool(claim_fold):
            if "wrong_label" not in classes:
                classes.append("wrong_label")
            signals["reference"] = "label_missing"
        if not classes:
            classes = ["wrong_label"]
        if field.page_index in quality:
            classes.insert(0, "image_quality")
            signals["imageQuality"] = quality[field.page_index]
        if iou < 1.0:
            signals["iou"] = round(iou, 4)

        findings.append(
            Finding(
                kind="matched",
                primary_class=_primary(classes),
                classes=tuple(dict.fromkeys(classes)),
                gt_id=field.id,
                prediction_id=pred.id,
                page_index=field.page_index,
                signals=signals,
            )
        )

    # Ground-truth fields without a prediction.
    for gi, field in enumerate(gt.fields):
        if gi in matched_gt:
            continue
        extra = extras.get(field.id, ReferenceExtra(False, "none", "unverified", ()))
        best_pred, best_iou, best_distance = _best_prediction(field, run.suggestions)
        classes: list[str] = []
        signals: dict[str, Any] = {"iou": round(best_iou, 4)}
        if field.page_index in quality:
            classes.append("image_quality")
            signals["imageQuality"] = quality[field.page_index]
        elif best_iou >= iou_threshold * 0.4:
            classes.append("field_geometry")
            signals["geometry"] = "near_miss_iou"
        elif best_distance <= 15.0:
            classes.append("field_geometry")
            signals["geometry"] = "box_offset"
            signals["centerDistancePt"] = round(best_distance, 2)
        elif field.label and any(
            pred.page_index == field.page_index
            and fold_for_comparison(pred.label_text) == fold_for_comparison(field.label)
            for pred in run.suggestions
        ):
            classes.append("ambiguous_assignment")
            signals["assignment"] = "label_claimed_without_box"
        else:
            classes.append("field_geometry")
            signals["geometry"] = "no_candidate"
            signals["centerDistancePt"] = round(best_distance, 2)
        findings.append(
            Finding(
                kind="unmatched_gt",
                primary_class=_primary(classes),
                classes=tuple(dict.fromkeys(classes)),
                gt_id=field.id,
                prediction_id=None,
                page_index=field.page_index,
                signals=signals,
            )
        )

    # Predictions without a ground-truth field.
    matched_gt_labels = {
        fold_for_comparison(gt.fields[gi].label)
        for gi in matched_gt
        if gt.fields[gi].label
    }
    unmatched_gt_labels = {
        fold_for_comparison(field.label)
        for gi, field in enumerate(gt.fields)
        if gi not in matched_gt and field.label
    }
    for pi, pred in enumerate(run.suggestions):
        if pi in matched_pred:
            continue
        best_gt, best_iou, best_distance = _best_gt(pred, gt.fields)
        claim_fold = fold_for_comparison(pred.label_text)
        classes = []
        signals: dict[str, Any] = {"iou": round(best_iou, 4)}
        if pred.page_index in quality:
            classes.append("image_quality")
            signals["imageQuality"] = quality[pred.page_index]
        elif best_iou >= iou_threshold * 0.4:
            classes.append("field_geometry")
            signals["geometry"] = "prediction_near_miss_iou"
        elif best_distance <= 15.0:
            classes.append("field_geometry")
            signals["geometry"] = "prediction_box_offset"
            signals["centerDistancePt"] = round(best_distance, 2)
        elif claim_fold and claim_fold in unmatched_gt_labels:
            classes.append("field_geometry")
            signals["geometry"] = "box_misplaced"
        elif claim_fold and claim_fold in matched_gt_labels:
            classes.append("ambiguous_assignment")
            signals["assignment"] = "duplicate_claim"
        else:
            classes.append("field_geometry")
            signals["geometry"] = "spurious_prediction"
        findings.append(
            Finding(
                kind="unmatched_prediction",
                primary_class=_primary(classes),
                classes=tuple(dict.fromkeys(classes)),
                gt_id=None,
                prediction_id=pred.id,
                page_index=pred.page_index,
                signals=signals,
            )
        )

    findings.sort(
        key=lambda item: (
            item.kind,
            item.page_index,
            item.gt_id or "",
            item.prediction_id or "",
        )
    )

    ambiguous = sum(1 for field in gt.fields if extras.get(field.id, ReferenceExtra(False, "none", "unverified", ())).label_ambiguous)
    unverified = sum(1 for field in gt.fields if extras.get(field.id, ReferenceExtra(False, "none", "unverified", ())).verification == "unverified")
    missing_labels = sum(1 for field in gt.fields if field.label is None)
    reference_quality = {
        "gtFields": len(gt.fields),
        "ambiguousLabels": ambiguous,
        "unverifiedFields": unverified,
        "missingLabels": missing_labels,
        "labelRequired": sum(1 for field in gt.fields if field.label_required),
    }

    label_effect = LabelEffect(
        claims=claims,
        raw_exact=raw_exact,
        fold_equal=fold_equal,
        textnorm_equal=textnorm_equal,
        fixed_ids=tuple(fixed_ids),
        broken_ids=tuple(broken_ids),
        rule_counts=dict(sorted(rule_counts.items())),
    )

    return DiagnosticsReport(
        run_suite_id=run.suite_id,
        gt_suite_id=gt.suite_id,
        gt_family=gt.family,
        gt_split=gt.split,
        source_sha256=gt.source_sha256,
        iou_threshold=iou_threshold,
        gt_fields=len(gt.fields),
        predictions=len(run.suggestions),
        labeled_predictions=sum(1 for pred in run.suggestions if pred.label_text),
        matched_pairs=len(pairs),
        label_effect=label_effect,
        reference_quality=reference_quality,
        findings=tuple(findings),
    )
