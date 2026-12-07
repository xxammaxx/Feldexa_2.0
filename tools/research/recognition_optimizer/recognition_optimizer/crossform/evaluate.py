"""Deterministic scoring, aggregation and baseline comparison.

Scoring delegates to :mod:`recognition_optimizer.benchmark.metrics`, the pinned
reference implementation of ``tools/metrics/field_metrics.dart``. The harness
adds exact fractions for every headline metric, family and global aggregates,
macro averages, worst-case selection and explicit field/label/type gaps.
"""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

from ..benchmark.metrics import compute_metrics
from ..benchmark.runs import InputError, load_prediction_run
from .dataset import (
    CrossformError, Dataset, PredictionSource, _sha256_file,
)

RATE_DECIMALS = 6

# Simple metric name -> path inside a form/family block.
METRICS: dict[str, tuple[str, ...]] = {
    "detectionTypeAgnosticPrecision": ("detection", "typeAgnostic", "precision"),
    "detectionTypeAgnosticRecall": ("detection", "typeAgnostic", "recall"),
    "detectionTypeAgnosticF1": ("detection", "typeAgnostic", "f1"),
    "detectionSameTypePrecision": ("detection", "sameType", "precision"),
    "detectionSameTypeRecall": ("detection", "sameType", "recall"),
    "detectionSameTypeF1": ("detection", "sameType", "f1"),
    "labelAccuracy": ("labels", "accuracy"),
    "labelCoverage": ("labels", "coverage"),
    "endToEndLabelRecall": ("labels", "endToEndRecall"),
    "labelPrecision": ("labels", "precision"),
    "labelF1": ("labels", "f1"),
    "exactLabelMatch": ("labels", "exactMatch"),
    "normalizedLabelMatch": ("labels", "normalizedMatch"),
    "typeAccuracy": ("types", "accuracy"),
    "fullyCorrectRate": ("fullyCorrect", "rate"),
    "fieldMatchRate": ("gaps", "field", "matchRate"),
    "labelE2ECorrectRate": ("gaps", "label", "e2eCorrectRate"),
    "labelCoverageRate": ("gaps", "label", "coverageRate"),
    "sameTypeRate": ("gaps", "type", "sameTypeRate"),
}

# Metrics watched by the regression gate by default. Coverage and type gaps
# are included because a candidate that trades correct labels for raw recall
# must not pass silently.
DEFAULT_REGRESSION_METRICS: tuple[str, ...] = (
    "fullyCorrectRate",
    "endToEndLabelRecall",
    "labelAccuracy",
    "labelCoverage",
    "typeAccuracy",
    "detectionTypeAgnosticPrecision",
    "detectionTypeAgnosticRecall",
    "detectionSameTypeRecall",
)

TYPE_ORDER = ("text", "number", "date", "checkbox", "multiline", "signature")
PRIMARY_METRIC = "fullyCorrectRate"


def fraction(numerator: int, denominator: int) -> dict[str, Any]:
    return {
        "value": round(float(numerator) / denominator, RATE_DECIMALS)
        if denominator else 0.0,
        "numerator": int(numerator),
        "denominator": int(denominator),
    }


def _harmonic(numerator: int, denominator: int,
              other_numerator: int, other_denominator: int) -> dict[str, Any]:
    """Exact harmonic mean of two fractions; 0/0 when either is empty."""
    if numerator <= 0 or other_numerator <= 0 or denominator <= 0 \
            or other_denominator <= 0:
        return fraction(0, 0)
    num = 2 * numerator * other_numerator
    den = numerator * other_denominator + other_numerator * denominator
    return fraction(num, den)


def _counters_from_metrics(metrics: Mapping[str, Any],
                           label_required: int) -> dict[str, Any]:
    matching = metrics["matching"]
    labels = metrics["labels"]
    types = metrics["types"]
    agnostic = metrics["detection"]["typeAgnostic"]
    same_type = metrics["detection"]["sameType"]
    fully = metrics["counts"]["fullyCorrect"]

    def pair(block: Mapping[str, Any]) -> tuple[int, int]:
        return int(block["numerator"]), int(block["denominator"])

    acc_num, acc_den = pair(labels["accuracy"])
    cov_num, cov_den = pair(labels["coverage"])
    e2e_num, e2e_den = pair(labels["endToEndRecall"])
    pre_num, pre_den = pair(labels["precision"])
    exact_num, exact_den = pair(labels["exactMatch"])
    norm_num, norm_den = pair(labels["normalizedMatch"])
    counters = {
        "gt_fields": int(matching["gtFields"]),
        "label_required": int(label_required),
        "predictions": int(metrics["predictions"]["count"]),
        "matched": int(matching["matchedPairs"]),
        "ta_tp": int(agnostic["tp"]), "ta_fp": int(agnostic["fp"]),
        "ta_fn": int(agnostic["fn"]),
        "st_tp": int(same_type["tp"]), "st_fp": int(same_type["fp"]),
        "st_fn": int(same_type["fn"]),
        "label_correct": acc_num, "label_matched": acc_den,
        "coverage_claimed": cov_num, "coverage_matched": cov_den,
        "e2e_correct": e2e_num, "e2e_label_required": e2e_den,
        "label_claims": pre_den, "label_precision_correct": pre_num,
        "exact_correct": exact_num, "exact_verifiable": exact_den,
        "normalized_correct": norm_num, "normalized_verifiable": norm_den,
        "type_correct": int(types["correct"]),
        "type_matched": int(types["matchedPairs"]),
        "fully_correct": int(fully["count"]),
        "fully_denominator": int(fully["denominator"]),
        "confusion": {
            f"{item['gtType']}|{item['predictedType']}": int(item["count"])
            for item in types["confusionMatrix"]
        },
    }
    return counters


def _add_counters(target: dict[str, Any], source: Mapping[str, Any]) -> None:
    for key, value in source.items():
        if key == "confusion":
            bucket = target.setdefault("confusion", {})
            for name, count in value.items():
                bucket[name] = bucket.get(name, 0) + int(count)
        else:
            target[key] = target.get(key, 0) + int(value)


def _empty_counters() -> dict[str, Any]:
    return {"confusion": {}}


def _confusion(counters: Mapping[str, Any]) -> list[dict[str, Any]]:
    raw: dict[str, int] = counters.get("confusion", {})
    pairs = []
    for name, count in raw.items():
        gt_type, predicted_type = name.split("|", 1)
        pairs.append((gt_type, predicted_type, count))
    ordered = [item for item in TYPE_ORDER if any(pair[0] == item for pair in pairs)]
    ordered += sorted({pair[0] for pair in pairs} - set(TYPE_ORDER))
    matrix = []
    for gt_type in ordered:
        predicted = [item for item in TYPE_ORDER
                     if any(pair[0] == gt_type and pair[1] == item for pair in pairs)]
        predicted += sorted({pair[1] for pair in pairs if pair[0] == gt_type}
                            - set(TYPE_ORDER))
        for predicted_type in predicted:
            count = next(pair[2] for pair in pairs
                         if pair[0] == gt_type and pair[1] == predicted_type)
            matrix.append({"gtType": gt_type, "predictedType": predicted_type,
                           "count": count})
    return matrix


def _detection(counters: Mapping[str, Any], prefix: str) -> dict[str, Any]:
    tp = counters[f"{prefix}_tp"]
    fp = counters[f"{prefix}_fp"]
    fn = counters[f"{prefix}_fn"]
    precision = fraction(tp, tp + fp)
    recall = fraction(tp, tp + fn)
    f1 = fraction(2 * tp, 2 * tp + fp + fn) if tp else fraction(0, 0)
    return {"tp": tp, "fp": fp, "fn": fn, "precision": precision,
            "recall": recall, "f1": f1}


def block_from_counters(counters: Mapping[str, Any], *,
                        form_id: str | None = None,
                        family: str | None = None,
                        split: str | None = None) -> dict[str, Any]:
    gt_fields = counters["gt_fields"]
    matched = counters["matched"]
    label_accurate = counters["label_correct"]
    label_claims = counters["label_claims"]
    label_required = counters["label_required"]
    label_f1 = _harmonic(label_accurate, label_claims,
                         label_accurate, label_required)
    coverage_numerator = counters["coverage_claimed"]
    coverage_denominator = counters["coverage_matched"]
    e2e = fraction(counters["e2e_correct"], counters["e2e_label_required"])
    type_accuracy = fraction(counters["type_correct"], counters["type_matched"])
    block: dict[str, Any] = {}
    if form_id is not None:
        block["id"] = form_id
    if family is not None:
        block["family"] = family
    if split is not None:
        block["split"] = split
    block.update({
        "gtFields": gt_fields,
        "labelRequired": label_required,
        "predictions": counters["predictions"],
        "matched": matched,
        "detection": {
            "typeAgnostic": _detection(counters, "ta"),
            "sameType": _detection(counters, "st"),
        },
        "labels": {
            "accuracy": fraction(label_accurate, counters["label_matched"]),
            "coverage": fraction(coverage_numerator, coverage_denominator),
            "endToEndRecall": e2e,
            "precision": fraction(counters["label_precision_correct"], label_claims),
            "f1": label_f1,
            "exactMatch": fraction(counters["exact_correct"],
                                   counters["exact_verifiable"]),
            "normalizedMatch": fraction(counters["normalized_correct"],
                                        counters["normalized_verifiable"]),
        },
        "types": {
            "correct": counters["type_correct"],
            "matchedPairs": counters["type_matched"],
            "accuracy": type_accuracy,
            "confusionMatrix": _confusion(counters),
        },
        "fullyCorrect": {
            "count": counters["fully_correct"],
            "denominator": counters["fully_denominator"],
            "rate": fraction(counters["fully_correct"], counters["fully_denominator"]),
        },
        "gaps": {
            "field": {
                "unmatchedGt": gt_fields - matched,
                "falsePredictions": counters["predictions"] - matched,
                "matchRate": fraction(matched, gt_fields),
            },
            "label": {
                # Label-accuracy gap: matched GT fields that carry a label.
                # The two counts below are disjoint and sum to label_matched
                # minus label_correct.
                "matchedLabeledWithoutClaim": (counters["label_matched"]
                                               - counters["normalized_verifiable"]),
                "matchedWrongNormalizedClaim": (counters["normalized_verifiable"]
                                                - counters["label_correct"]),
                "matchedLabeledGapTotal": (counters["label_matched"]
                                           - counters["label_correct"]),
                # Coverage gap: matched label-required fields without any
                # claim. A different denominator; it includes label-required
                # fields whose GT label text is absent or ambiguous.
                "matchedLabelRequiredWithoutClaim": (coverage_denominator
                                                     - coverage_numerator),
                "labelRequiredUncorrectedE2E": label_required - counters["e2e_correct"],
                "matchedLabeledWithoutClaimRate": fraction(
                    counters["label_matched"] - counters["normalized_verifiable"],
                    counters["label_matched"]),
                "matchedWrongNormalizedClaimRate": fraction(
                    counters["normalized_verifiable"] - counters["label_correct"],
                    counters["label_matched"]),
                "matchedLabeledGapRate": fraction(
                    counters["label_matched"] - counters["label_correct"],
                    counters["label_matched"]),
                "e2eCorrectRate": e2e,
                "coverageRate": fraction(coverage_numerator, coverage_denominator),
            },
            "type": {
                "wrongType": counters["type_matched"] - counters["type_correct"],
                "sameTypeRate": type_accuracy,
            },
        },
    })
    return block


def metric_value(block: Mapping[str, Any], name: str) -> dict[str, Any]:
    value: Any = block
    for part in METRICS[name]:
        value = value[part]
    return value


def _metric_rate(block: Mapping[str, Any], name: str) -> float | None:
    value = metric_value(block, name)
    denominator = int(value["denominator"])
    if denominator <= 0:
        return None
    return float(value["numerator"]) / denominator


def _macro(blocks: Iterable[Mapping[str, Any]]) -> dict[str, Any]:
    blocks = list(blocks)
    out: dict[str, Any] = {}
    for name in METRICS:
        values = [rate for block in blocks
                  if (rate := _metric_rate(block, name)) is not None]
        out[name] = {
            "mean": round(sum(values) / len(values), RATE_DECIMALS)
            if values else None,
            "samples": len(values),
        }
    return out


def _worst(blocks: Mapping[str, Mapping[str, Any]]) -> dict[str, Any]:
    """Lowest value per metric, ties broken by id for determinism."""
    by_metric: dict[str, Any] = {}
    for name in METRICS:
        candidates = [(identifier, block, _metric_rate(block, name))
                      for identifier, block in blocks.items()]
        candidates = [item for item in candidates if item[2] is not None]
        if not candidates:
            by_metric[name] = {"id": None, "value": None}
            continue
        identifier, _block, rate = min(candidates, key=lambda item: (item[2], item[0]))
        by_metric[name] = {"id": identifier, "value": round(rate, RATE_DECIMALS)}
    return {"byMetric": by_metric}


def _source_list(predictions: Mapping[str, PredictionSource]) -> list[dict[str, Any]]:
    grouped: dict[str, dict[str, Any]] = {}
    for source in predictions.values():
        item = grouped.setdefault(source.source_label, {
            "label": source.source_label,
            "head": source.head,
            "evidenceClass": source.evidence_class,
            "forms": 0,
        })
        item["forms"] += 1
        if item["head"] is None and source.head is not None:
            item["head"] = source.head
        if item["evidenceClass"] is None and source.evidence_class is not None:
            item["evidenceClass"] = source.evidence_class
    return [grouped[key] for key in sorted(grouped)]


def _predictions_fingerprint(predictions: Mapping[str, PredictionSource]) -> str:
    lines = [f"{form_id}\t{source.sha256}"
             for form_id, source in sorted(predictions.items())]
    return hashlib.sha256("\n".join(lines).encode("utf-8")).hexdigest()


def evaluate(dataset: Dataset, predictions: Mapping[str, PredictionSource], *,
             allow_missing: bool = False, allow_extra: bool = True,
             verify_source_sha: bool = True) -> dict[str, Any]:
    """Score every GT form against its prediction record.

    Missing or unknown forms fail closed unless the caller explicitly allows
    them; the evaluator records such forms instead of inventing zero scores.
    """
    missing = [entry.id for entry in dataset.entries if entry.id not in predictions]
    extra = sorted(set(predictions) - set(dataset.by_id))
    if missing and not allow_missing:
        raise CrossformError(f"missing prediction records: {missing}")
    if extra and not allow_extra:
        raise CrossformError(f"prediction records without GT: {extra}")

    forms: dict[str, Any] = {}
    families: dict[str, dict[str, Any]] = {}
    total = _empty_counters()
    family_counters: dict[str, dict[str, Any]] = {}
    form_blocks: dict[str, Any] = {}

    for entry in dataset.entries:
        source = predictions.get(entry.id)
        if source is None:
            continue
        try:
            run = load_prediction_run(source.path)
        except InputError as error:
            raise CrossformError(f"{entry.id}: {error}") from error
        if run.form_id is not None and run.form_id != entry.id:
            raise CrossformError(
                f"{entry.id}: prediction file carries form id {run.form_id}")
        if verify_source_sha and run.source_sha256 is not None \
                and run.source_sha256 != entry.source_sha256:
            raise CrossformError(
                f"{entry.id}: prediction source sha {run.source_sha256} != GT source "
                f"{entry.source_sha256}")
        truth = dataset.load_truth(entry.id)
        label_required = sum(1 for field in truth.gt_fields if field.label_required)
        metrics = compute_metrics(truth, run.predictions)
        counters = _counters_from_metrics(metrics, label_required)
        block = block_from_counters(
            counters, form_id=entry.id, family=entry.family, split=entry.split)
        block["evidence"] = {
            "gtSha256": entry.gt_sha256,
            "sourcePdfSha256": entry.source_sha256,
            "predictionsSha256": source.sha256,
            "predictionsLabel": source.label,
        }
        forms[entry.id] = block
        form_blocks[entry.id] = block
        _add_counters(total, counters)
        _add_counters(family_counters.setdefault(entry.family, _empty_counters()),
                      counters)

    for family in sorted(family_counters):
        families[family] = block_from_counters(family_counters[family],
                                               family=family)
    all_block = block_from_counters(total)
    worst_family = _worst(families)
    worst_form = _worst(forms)
    result: dict[str, Any] = {
        "schemaVersion": 1,
        "kind": "fex-de-crossform-evaluation",
        "metricDefinition": (
            "tools/metrics/field_metrics.dart semantics via "
            "recognition_optimizer.benchmark.metrics: IoU >= 0.5 on the same "
            "page, official label normalizer, matched pairs greedy by IoU."),
        "dataset": dict(dataset.public(), predictionsFingerprint=_predictions_fingerprint(predictions),
                        sources=_source_list(predictions),
                        gtForms=len(forms),
                        missingForms=missing,
                        extraForms=extra),
        "forms": forms,
        "families": families,
        "all": all_block,
        "macro": {
            "overForms": _macro(forms.values()),
            "overFamilies": _macro(families.values()),
        },
        "worst": {
            "primaryMetric": PRIMARY_METRIC,
            "family": worst_family["byMetric"][PRIMARY_METRIC],
            "form": worst_form["byMetric"][PRIMARY_METRIC],
            "byFamilyMetric": worst_family["byMetric"],
            "byFormMetric": worst_form["byMetric"],
        },
    }
    return result


def load_evaluation(path: str | Path) -> dict[str, Any]:
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise CrossformError(f"evaluation not found: {path}") from error
    except json.JSONDecodeError as error:
        raise CrossformError(f"evaluation is not JSON: {path}") from error
    if not isinstance(data, dict) or data.get("kind") not in (
            "fex-de-crossform-evaluation", "fex-de-crossform-baseline"):
        raise CrossformError("file is not a cross-form evaluation or baseline")
    return data


def load_baseline(path: str | Path) -> dict[str, Any]:
    data = load_evaluation(path)
    if data.get("kind") != "fex-de-crossform-baseline":
        raise CrossformError("file is not a frozen cross-form baseline")
    return data


def build_baseline(evaluation: Mapping[str, Any], *, baseline_id: str,
                   base_commit: str | None = None,
                   notes: Sequence[str] = ()) -> dict[str, Any]:
    baseline = copy.deepcopy(dict(evaluation))
    baseline["kind"] = "fex-de-crossform-baseline"
    baseline["baselineId"] = baseline_id
    baseline["baseCommit"] = base_commit
    baseline["notes"] = list(notes)
    return baseline


def _rate(block_or_fraction: Mapping[str, Any]) -> float:
    fraction_block = block_or_fraction
    if "numerator" in fraction_block and "denominator" in fraction_block:
        denominator = int(fraction_block["denominator"])
        return float(fraction_block["numerator"]) / denominator if denominator else 0.0
    return float(fraction_block.get("value") or 0.0)


def compare_evaluation(baseline: Mapping[str, Any], candidate: Mapping[str, Any],
                       *, tolerance: float = 0.0,
                       tracked_metrics: Sequence[str] = DEFAULT_REGRESSION_METRICS,
                       allow_dataset_change: bool = False) -> dict[str, Any]:
    if tolerance < 0:
        raise CrossformError("tolerance must be non-negative")
    unknown = [name for name in tracked_metrics if name not in METRICS]
    if unknown:
        raise CrossformError(f"unknown tracked metric(s): {unknown}")
    baseline_forms = baseline.get("forms") or {}
    candidate_forms = candidate.get("forms") or {}
    if not isinstance(baseline_forms, dict) or not isinstance(candidate_forms, dict):
        raise CrossformError("evaluations must carry a forms object")
    missing = sorted(set(baseline_forms) - set(candidate_forms))
    extra = sorted(set(candidate_forms) - set(baseline_forms))
    regressions: list[dict[str, Any]] = []
    improvements: list[dict[str, Any]] = []
    form_rows: dict[str, Any] = {}
    gt_hash_mismatches: list[dict[str, Any]] = []

    for form_id in sorted(set(baseline_forms) & set(candidate_forms)):
        before = baseline_forms[form_id]
        after = candidate_forms[form_id]
        before_evidence = before.get("evidence") or {}
        after_evidence = after.get("evidence") or {}
        if before_evidence.get("gtSha256") != after_evidence.get("gtSha256"):
            gt_hash_mismatches.append({
                "formId": form_id,
                "baseline": before_evidence.get("gtSha256"),
                "candidate": after_evidence.get("gtSha256"),
            })
        deltas: dict[str, Any] = {}
        form_regressions: list[str] = []
        form_improvements: list[str] = []
        for name in METRICS:
            before_value = metric_value(before, name)
            after_value = metric_value(after, name)
            before_rate = _rate(before_value)
            after_rate = _rate(after_value)
            delta_rate = after_rate - before_rate
            deltas[name] = {
                "baseline": dict(before_value),
                "candidate": dict(after_value),
                "numeratorDelta": int(after_value["numerator"]) - int(before_value["numerator"]),
                "denominatorDelta": (int(after_value["denominator"])
                                     - int(before_value["denominator"])),
                "rateDelta": round(delta_rate, RATE_DECIMALS),
            }
            if name in tracked_metrics:
                if delta_rate < -tolerance:
                    form_regressions.append(name)
                    regressions.append({
                        "formId": form_id, "metric": name,
                        "baseline": _rate_object(before_value),
                        "candidate": _rate_object(after_value),
                        "rateDelta": round(delta_rate, RATE_DECIMALS),
                    })
                elif delta_rate > tolerance:
                    form_improvements.append(name)
                    improvements.append({
                        "formId": form_id, "metric": name,
                        "baseline": _rate_object(before_value),
                        "candidate": _rate_object(after_value),
                        "rateDelta": round(delta_rate, RATE_DECIMALS),
                    })
        if form_regressions:
            status = "regressed"
        elif form_improvements:
            status = "improved"
        elif any(delta["rateDelta"] != 0 for delta in deltas.values()):
            status = "changed"
        else:
            status = "unchanged"
        form_rows[form_id] = {
            "status": status,
            "regressedMetrics": form_regressions,
            "improvedMetrics": form_improvements,
            "metrics": deltas,
            "evidence": {
                "baselinePredictionsSha256":
                    before_evidence.get("predictionsSha256"),
                "candidatePredictionsSha256":
                    after_evidence.get("predictionsSha256"),
            },
        }

    for form_id in missing:
        regressions.append({
            "formId": form_id, "metric": "form.missing",
            "baseline": metric_value(baseline_forms[form_id], PRIMARY_METRIC),
            "candidate": None, "rateDelta": None,
        })
        form_rows[form_id] = {"status": "missing", "regressedMetrics": ["form.missing"],
                              "improvedMetrics": [], "metrics": {},
                              "evidence": {}}
    for form_id in extra:
        form_rows[form_id] = {"status": "extra", "regressedMetrics": [],
                              "improvedMetrics": [], "metrics": {},
                              "evidence": {}}

    baseline_dataset = baseline.get("dataset") or {}
    candidate_dataset = candidate.get("dataset") or {}
    manifest_changed = (baseline_dataset.get("manifestSha256")
                        != candidate_dataset.get("manifestSha256"))
    dataset_mismatch = bool(gt_hash_mismatches) or manifest_changed
    dataset_issue = dataset_mismatch and not allow_dataset_change
    if dataset_issue:
        regressions.append({
            "formId": None, "metric": "dataset.ground-truth",
            "baseline": baseline_dataset.get("manifestSha256"),
            "candidate": candidate_dataset.get("manifestSha256"),
            "rateDelta": None,
        })

    counts = {
        "baselineForms": len(baseline_forms),
        "candidateForms": len(candidate_forms),
        "commonForms": len(set(baseline_forms) & set(candidate_forms)),
        "missingForms": len(missing),
        "extraForms": len(extra),
        "regressedForms": sum(1 for row in form_rows.values()
                              if row["status"] == "regressed"),
        "improvedForms": sum(1 for row in form_rows.values()
                             if row["status"] == "improved"),
        "changedForms": sum(1 for row in form_rows.values()
                            if row["status"] == "changed"),
        "unchangedForms": sum(1 for row in form_rows.values()
                              if row["status"] == "unchanged"),
        "regressions": len(regressions),
        "improvements": len(improvements),
        "gtHashMismatches": len(gt_hash_mismatches),
    }
    if dataset_issue:
        status = "DATASET_MISMATCH"
    elif regressions:
        status = "REGRESSION"
    else:
        status = "PASS"
    return {
        "schemaVersion": 1,
        "kind": "fex-de-crossform-comparison",
        "status": status,
        "tolerance": tolerance,
        "trackedMetrics": list(tracked_metrics),
        "summary": counts,
        "dataset": {
            "baselineFingerprint": baseline_dataset.get("fingerprint"),
            "candidateFingerprint": candidate_dataset.get("fingerprint"),
            "manifestChanged": manifest_changed,
            "gtHashMismatches": gt_hash_mismatches,
            "allowed": bool(allow_dataset_change),
        },
        "forms": form_rows,
        "regressions": regressions,
        "improvements": improvements,
    }


def _rate_object(value: Mapping[str, Any]) -> dict[str, Any]:
    numerator = int(value["numerator"])
    denominator = int(value["denominator"])
    return {"value": round(numerator / denominator, RATE_DECIMALS)
            if denominator else 0.0,
            "numerator": numerator, "denominator": denominator}


def write_json(path: str | Path, value: Any) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=1, sort_keys=True) + "\n",
                    encoding="utf-8")
