#!/usr/bin/env python3
"""Consolidate and verify the frozen FEX-DE cross-form benchmark.

The script is evidence-only. It reads the committed ground truth, the two
retained product prediction runs, and the official per-form metric files. It
verifies document identity, cross-file SHA-256 bindings, label/type counts and
metric consistency, then writes ``manifest.json`` and ``verification.json``.

No product code, scorer, threshold, ground truth or prediction is changed.
No ground truth or text layer is used as recognition input; scoring is
post-hoc only.

Usage:
    python3 reports/fex-de/crossform-benchmark-2026-12-07/harness/consolidate_benchmark.py

Optional host checks (PDFs stay host-local):
    FEX_DE_CORPUS_DIR=/path/to/corpus/fex-de \
    python3 .../consolidate_benchmark.py --check-host-pdfs --check-missing-pdf
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import sys
from collections import Counter, defaultdict
from datetime import date
from pathlib import Path
from typing import Any

LABEL_VERIFICATION = ("none", "text-confirmed", "ambiguous")
VERIFICATION = (
    "widget-rect+vector-confirmed",
    "widget-rect+text-confirmed",
    "vector-only",
    "unverified",
)
EXCLUSION_REASONS = (
    "pushbutton",
    "hidden",
    "screen-only",
    "zero-size",
    "calculation-helper",
    "out-of-page",
)


class VerificationError(RuntimeError):
    """A benchmark invariant failed."""


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def require(condition: bool, message: str) -> None:
    if not condition:
        raise VerificationError(message)


def filled(counter: Counter[str], keys: tuple[str, ...]) -> dict[str, int]:
    return {key: counter.get(key, 0) for key in keys}


def load_extractor(repo_root: Path):
    path = repo_root / "tools" / "corpus" / "fex-de" / "extract_ground_truth.py"
    spec = importlib.util.spec_from_file_location("fex_de_extract_ground_truth", path)
    require(spec is not None and spec.loader is not None, f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def rate(numerator: int, denominator: int) -> dict[str, Any]:
    return {
        "value": (numerator / denominator) if denominator else 0.0,
        "numerator": numerator,
        "denominator": denominator,
    }


def aggregate_metrics(metric_docs: list[dict[str, Any]]) -> dict[str, Any]:
    """Aggregate official per-form metrics without re-scoring.

    Detection and label numerators/denominators are additive by definition.
    Label F1 is recomputed from the aggregated label precision and end-to-end
    recall, exactly as ``field_metrics.dart`` defines it.
    """

    def sum_rate(parent: str, key: str) -> dict[str, Any]:
        numerator = sum(doc[parent][key]["numerator"] for doc in metric_docs)
        denominator = sum(doc[parent][key]["denominator"] for doc in metric_docs)
        return rate(numerator, denominator)

    def detection(prefix: str) -> dict[str, Any]:
        tp = sum(doc["detection"][prefix]["tp"] for doc in metric_docs)
        fp = sum(doc["detection"][prefix]["fp"] for doc in metric_docs)
        fn = sum(doc["detection"][prefix]["fn"] for doc in metric_docs)
        precision = tp / (tp + fp) if tp + fp else 0.0
        recall = tp / (tp + fn) if tp + fn else 0.0
        f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
        return {
            "tp": tp,
            "fp": fp,
            "fn": fn,
            "precision": rate(tp, tp + fp),
            "recall": rate(tp, tp + fn),
            "f1": f1,
        }

    label_accuracy = sum_rate("labels", "accuracy")
    label_precision = sum_rate("labels", "precision")
    e2e_recall = sum_rate("labels", "endToEndRecall")
    precision_value = label_precision["value"]
    recall_value = e2e_recall["value"]
    label_f1 = (
        2 * precision_value * recall_value / (precision_value + recall_value)
        if precision_value + recall_value
        else 0.0
    )
    fully_correct = sum(doc["counts"]["fullyCorrect"]["count"] for doc in metric_docs)
    fully_correct_denominator = sum(
        doc["counts"]["fullyCorrect"]["rate"]["denominator"] for doc in metric_docs
    )
    return {
        "gtFields": sum(doc["gt"]["fieldCount"] for doc in metric_docs),
        "predictions": sum(doc["predictions"]["count"] for doc in metric_docs),
        "matched": sum(doc["matching"]["matchedPairs"] for doc in metric_docs),
        "detectionTypeAgnostic": detection("typeAgnostic"),
        "detectionSameType": detection("sameType"),
        "labelAccuracy": label_accuracy,
        "labelCoverage": sum_rate("labels", "coverage"),
        "endToEndLabelRecall": e2e_recall,
        "labelPrecision": label_precision,
        "labelF1": label_f1,
        "exactLabelMatch": sum_rate("labels", "exactMatch"),
        "normalizedLabelMatch": sum_rate("labels", "normalizedMatch"),
        "typeAccuracy": sum_rate("types", "accuracy"),
        "fullyCorrect": {
            "count": fully_correct,
            "rate": rate(fully_correct, fully_correct_denominator),
        },
    }


def normalize_label(text: str | None) -> str:
    if not text:
        return ""
    value = " ".join(str(text).split()).strip().lower()
    value = (
        value.replace("ä", "ae")
        .replace("ö", "oe")
        .replace("ü", "ue")
        .replace("ß", "ss")
    )
    out: list[str] = []
    pending_space = False
    for char in value:
        if char.isalnum():
            out.append(char)
            pending_space = False
        elif not pending_space:
            out.append(" ")
            pending_space = True
    return " ".join("".join(out).split())


def gt_rect(field: dict[str, Any]) -> dict[str, float]:
    rect = field["rect"]
    return {
        "x": rect["xPt"],
        "y": rect["yPt"],
        "width": rect["widthPt"],
        "height": rect["heightPt"],
    }


def iou(a: dict[str, float], b: dict[str, float]) -> float:
    ax0, ay0 = a["x"], a["y"]
    ax1, ay1 = ax0 + a["width"], ay0 + a["height"]
    bx0, by0 = b["x"], b["y"]
    bx1, by1 = bx0 + b["width"], by0 + b["height"]
    ix0, iy0 = max(ax0, bx0), max(ay0, by0)
    ix1, iy1 = min(ax1, bx1), min(ay1, by1)
    if ix1 <= ix0 or iy1 <= iy0:
        return 0.0
    intersection = (ix1 - ix0) * (iy1 - iy0)
    union = (ax1 - ax0) * (ay1 - ay0) + (bx1 - bx0) * (by1 - by0) - intersection
    return intersection / union if union else 0.0


def match_pairs(gt_fields: list[dict[str, Any]], predictions: list[dict[str, Any]]):
    """Reproduce the official deterministic matching order."""
    candidates: list[tuple[float, int, int]] = []
    for gt_index, gt_field in enumerate(gt_fields):
        rect = gt_rect(gt_field)
        for pred_index, prediction in enumerate(predictions):
            if prediction["pageIndex"] != gt_field["pageIndex"]:
                continue
            overlap = iou(rect, prediction["rect"])
            if overlap >= 0.5:
                candidates.append((-overlap, gt_index, pred_index))
    candidates.sort()
    used_gt: set[int] = set()
    used_pred: set[int] = set()
    pairs: list[tuple[int, int]] = []
    for _, gt_index, pred_index in candidates:
        if gt_index in used_gt or pred_index in used_pred:
            continue
        used_gt.add(gt_index)
        used_pred.add(pred_index)
        pairs.append((gt_index, pred_index))
    return pairs


def label_error_split(
    gt_fields: list[dict[str, Any]], predictions: list[dict[str, Any]]
) -> dict[str, int]:
    split = {"matchedLabeled": 0, "correct": 0, "noClaim": 0, "wrongText": 0}
    for gt_index, pred_index in match_pairs(gt_fields, predictions):
        gt_label = gt_fields[gt_index].get("label")
        if gt_label is None:
            continue
        split["matchedLabeled"] += 1
        claim = predictions[pred_index].get("labelText")
        if not claim or not str(claim).strip():
            split["noClaim"] += 1
            continue
        if normalize_label(claim) == normalize_label(gt_label):
            split["correct"] += 1
        else:
            split["wrongText"] += 1
    return split


def rounded_metrics(metric_doc: dict[str, Any]) -> dict[str, Any]:
    """Project an official metric document onto the benchmark fields."""

    def r(value: Any) -> Any:
        return round(value, 6) if isinstance(value, float) else value

    detection = {}
    for kind in ("typeAgnostic", "sameType"):
        source = metric_doc["detection"][kind]
        detection[kind] = {
            "tp": source["tp"],
            "fp": source["fp"],
            "fn": source["fn"],
            "precision": {
                "value": r(source["precision"]["value"]),
                "numerator": source["precision"]["numerator"],
                "denominator": source["precision"]["denominator"],
            },
            "recall": {
                "value": r(source["recall"]["value"]),
                "numerator": source["recall"]["numerator"],
                "denominator": source["recall"]["denominator"],
            },
            "f1": r(source["f1"]),
        }
    labels = {}
    for key in (
        "accuracy",
        "coverage",
        "endToEndRecall",
        "precision",
        "exactMatch",
        "normalizedMatch",
    ):
        source = metric_doc["labels"][key]
        labels[key] = {
            "value": r(source["value"]),
            "numerator": source["numerator"],
            "denominator": source["denominator"],
        }
    labels["f1"] = r(metric_doc["labels"]["f1"])
    types = {
        "accuracy": {
            "value": r(metric_doc["types"]["accuracy"]["value"]),
            "numerator": metric_doc["types"]["accuracy"]["numerator"],
            "denominator": metric_doc["types"]["accuracy"]["denominator"],
        }
    }
    return {
        "gtFields": metric_doc["gt"]["fieldCount"],
        "predictions": metric_doc["predictions"]["count"],
        "matched": metric_doc["matching"]["matchedPairs"],
        "detection": detection,
        "labels": labels,
        "types": types,
        "fullyCorrect": {
            "count": metric_doc["counts"]["fullyCorrect"]["count"],
            "rate": {
                "value": r(metric_doc["counts"]["fullyCorrect"]["rate"]["value"]),
                "numerator": metric_doc["counts"]["fullyCorrect"]["rate"]["numerator"],
                "denominator": metric_doc["counts"]["fullyCorrect"]["rate"]["denominator"],
            },
        },
        "gtMissing": {
            "count": metric_doc["counts"]["gtMissing"]["count"],
            "rate": {
                "value": r(metric_doc["counts"]["gtMissing"]["rate"]["value"]),
                "numerator": metric_doc["counts"]["gtMissing"]["rate"]["numerator"],
                "denominator": metric_doc["counts"]["gtMissing"]["rate"]["denominator"],
            },
        },
        "falsePredictions": {
            "count": metric_doc["counts"]["falsePredictions"]["count"],
            "rate": {
                "value": r(metric_doc["counts"]["falsePredictions"]["rate"]["value"]),
                "numerator": metric_doc["counts"]["falsePredictions"]["rate"]["numerator"],
                "denominator": metric_doc["counts"]["falsePredictions"]["rate"]["denominator"],
            },
        },
        "duplicateAssociations": metric_doc["matching"]["duplicateAssociations"],
        "geometry": {
            key: {
                "mean": r(metric_doc["geometry"][key]["mean"]),
                "median": r(metric_doc["geometry"][key]["median"]),
                "samples": metric_doc["geometry"][key]["samples"],
            }
            for key in (
                "iou",
                "dx",
                "dy",
                "cornerDistance",
                "widthDeviation",
                "heightDeviation",
            )
        },
        "typeConfusion": metric_doc["types"]["confusionMatrix"],
    }


def check_form(
    manifest_form: dict[str, Any],
    document: dict[str, Any],
    coverage_form: dict[str, Any],
    summary_form: dict[str, Any],
    metric_doc: dict[str, Any],
    metric_sha: str,
    gt_root: Path,
    corpus_entry: dict[str, Any] | None,
    extractor,
    host_pdf: Path | None,
) -> tuple[dict[str, Any], list[str]]:
    form_id = manifest_form["id"]
    split = manifest_form["split"]
    path = gt_root / manifest_form["path"]
    gt_sha = sha256_file(path)
    counts = document["counts"]
    fields = document["fields"]
    pages = document["pages"]
    type_counter = Counter(field["type"] for field in fields)
    label_ver_counter = Counter(field["labelVerification"] for field in fields)
    ver_counter = Counter(field["verification"] for field in fields)
    excluded_counter = Counter(widget["excludeReason"] for widget in document["excludedWidgets"])
    checks = {
        "path_split_directory": Path(manifest_form["path"]).parent.name == split,
        "source_sha_manifest_equals_form": manifest_form["sha256"] == document["form"]["sha256"],
        "source_sha_manifest_equals_source_binding": manifest_form["sha256"]
        == document["source"]["sourceBinding"]["sourcePdfSha256"],
        "gt_sha_coverage": gt_sha == coverage_form["gtSha256"],
        "gt_sha_metrics_summary": gt_sha == summary_form["gtSha256"],
        "family_consistent": manifest_form["family"]
        == document["form"]["family"]
        == coverage_form["family"]
        == summary_form["family"],
        "split_consistent": split == document["form"]["split"] == coverage_form["split"] == summary_form["split"],
        "page_count_consistent": manifest_form["pageCount"]
        == document["form"]["pageCount"]
        == len(pages)
        == coverage_form["pageCount"],
        "coordinate_space": document["source"]["coordinateSpace"] == "page-display-points-top-left",
        "rotations_zero": document["form"]["rotation"] == 0
        and all(page["rotation"] == 0 for page in pages),
        "paper_fields_len": counts["paperFieldCount"] == len(fields),
        "label_required_len": counts["labelRequired"] == len(fields),
        "widget_count_fields_plus_excluded": counts["widgetCount"]
        == len(fields) + len(document["excludedWidgets"]),
        "types_recomputed": counts["types"] == dict(sorted(type_counter.items())),
        "label_assigned_recomputed": counts["labelAssigned"] == sum(1 for field in fields if field["label"]),
        "label_ambiguous_recomputed": counts["labelAmbiguous"]
        == sum(1 for field in fields if field["labelAmbiguous"]),
        "label_verification_recomputed": counts["labelVerification"]
        == filled(label_ver_counter, LABEL_VERIFICATION),
        "verification_recomputed": counts["verification"] == filled(ver_counter, VERIFICATION),
        "excluded_counts_recomputed": counts["excluded"]
        == filled(excluded_counter, EXCLUSION_REASONS),
        "per_page_counts": [page["pageIndex"] for page in counts["byPage"]] == list(range(len(pages)))
        and sum(page["fields"] for page in counts["byPage"]) == len(fields)
        and sum(page["widgets"] for page in counts["byPage"]) == len(fields),
        "source_binding_counts": document["source"]["sourceBinding"]["paperFieldCount"] == len(fields)
        and document["source"]["sourceBinding"]["acroFormFieldCount"] == counts["widgetCount"],
        "manifest_counts_equal_document": manifest_form["counts"] == counts
        and coverage_form["fields"] == counts["paperFieldCount"]
        and coverage_form["widgetCount"] == counts["widgetCount"]
        and coverage_form["types"] == counts["types"]
        and coverage_form["labelVerification"] == counts["labelVerification"]
        and coverage_form["verification"] == counts["verification"],
        "metric_file_metadata": metric_doc["gt"]["document"]["sourceSha256"] == manifest_form["sha256"]
        and metric_doc["gt"]["fieldCount"] == counts["paperFieldCount"]
        and metric_doc["gt"]["labelRequiredCount"] == counts["labelRequired"]
        and metric_doc["gt"]["document"]["family"] == manifest_form["family"]
        and metric_doc["gt"]["document"]["split"] == split,
        "metric_matching_consistency": metric_doc["matching"]["gtFields"] == counts["paperFieldCount"]
        and metric_doc["matching"]["predictions"] == metric_doc["predictions"]["count"]
        and metric_doc["matching"]["matchedPairs"] == metric_doc["detection"]["typeAgnostic"]["tp"]
        and metric_doc["matching"]["unmatchedGt"]
        == counts["paperFieldCount"] - metric_doc["matching"]["matchedPairs"]
        and metric_doc["matching"]["unmatchedPredictions"]
        == metric_doc["predictions"]["count"] - metric_doc["matching"]["matchedPairs"],
        "type_confusion_sums_to_matched": sum(
            row["count"] for row in metric_doc["types"]["confusionMatrix"]
        )
        == metric_doc["matching"]["matchedPairs"],
    }
    try:
        extractor.validate_document(document)
        checks["extractor_contract_valid"] = True
    except Exception as error:  # noqa: BLE001 - evidence checker
        checks["extractor_contract_valid"] = False
        print(f"validator failed for {form_id}: {error}", file=sys.stderr)
    if corpus_entry is not None:
        checks["corpus_manifest_identity"] = (
            corpus_entry["sha256"] == manifest_form["sha256"]
            and corpus_entry["family"] == manifest_form["family"]
            and corpus_entry["split"] == split
            and corpus_entry["pageCount"] == manifest_form["pageCount"]
            and corpus_entry["acroForm"]["present"] is True
            and corpus_entry["acroForm"]["fieldCount"] == counts["widgetCount"]
        )
    if host_pdf is not None:
        checks["host_local_pdf_sha256"] = host_pdf.is_file() and sha256_file(host_pdf) == manifest_form["sha256"]
        checks["host_local_pdf_size"] = (
            host_pdf.is_file() and host_pdf.stat().st_size == corpus_entry["sizeBytes"]
        )
    failed = [name for name, passed in checks.items() if not passed]
    result = {
        "id": form_id,
        "family": manifest_form["family"],
        "split": split,
        "path": manifest_form["path"],
        "sourcePdfSha256": manifest_form["sha256"],
        "gtJsonSha256": gt_sha,
        "metricFileSha256": metric_sha,
        "pageCount": manifest_form["pageCount"],
        "fields": counts["paperFieldCount"],
        "widgets": counts["widgetCount"],
        "excludedWidgets": len(document["excludedWidgets"]),
        "types": counts["types"],
        "signatureFields": sum(1 for field in fields if field["type"] == "signature"),
        "excludedByReason": dict(sorted(excluded_counter.items())),
        "excludedByType": dict(
            sorted(Counter(widget.get("type", "unknown") for widget in document["excludedWidgets"]).items())
        ),
        "labelAssigned": counts["labelAssigned"],
        "labelAmbiguous": counts["labelAmbiguous"],
        "labelVerification": counts["labelVerification"],
        "verification": counts["verification"],
        "coordinateSpace": document["source"]["coordinateSpace"],
        "formRotation": document["form"]["rotation"],
        "pageRotations": [page["rotation"] for page in pages],
        "checks": checks,
        "checksPassed": sum(1 for passed in checks.values() if passed),
        "checksTotal": len(checks),
        "validation": "ok" if checks["extractor_contract_valid"] else "FAIL",
    }
    return result, failed


def main(argv: list[str] | None = None) -> int:
    repo_root_default = Path(__file__).resolve().parents[4]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=repo_root_default)
    parser.add_argument("--gt-root", type=Path)
    parser.add_argument("--dev-run", type=Path)
    parser.add_argument("--val-run", type=Path)
    parser.add_argument("--fresh-run", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--corpus-root", type=Path)
    parser.add_argument("--check-host-pdfs", action="store_true")
    parser.add_argument("--check-missing-pdf", action="store_true")
    parser.add_argument("--baseline-commit", default="3f87ecd67dd6d903f6a7cff9be6d78e77593a97f")
    parser.add_argument("--gt-freeze-commit", default="50f01b4c9de203ad5b6601347d261e85e3cdb02c")
    parser.add_argument("--generated-on", default=date.today().isoformat())
    args = parser.parse_args(argv)

    repo_root = args.repo_root.resolve()

    def default_run(name: str) -> Path:
        candidates = [
            repo_root / "reports/fex-de/corpus" / name,
            repo_root.parents[1] / "reports/fex-de/corpus" / name,
        ]
        for candidate in candidates:
            if candidate.is_dir():
                return candidate.resolve()
        return candidates[0].resolve()

    gt_root = (args.gt_root or repo_root / "reports/fex-de/crossform-gt-2026-12-07").resolve()
    dev_run = (args.dev_run or default_run("run-20261206-crossform-fix-on")).resolve()
    val_run = (args.val_run or default_run("run-20261207-crossform-gt-validation")).resolve()
    fresh_run = (args.fresh_run or default_run("run-20261207-crossform-main-3f87ecd")).resolve()
    out_dir = (args.out or Path(__file__).resolve().parents[1]).resolve()
    corpus_root_value = args.corpus_root or os.environ.get("FEX_DE_CORPUS_DIR")
    corpus_root = Path(corpus_root_value).resolve() if corpus_root_value else None

    manifest = load_json(gt_root / "manifest.json")
    coverage = load_json(gt_root / "coverage.json")
    metrics_summary = load_json(gt_root / "metrics-summary.json")
    existing_gt_audit = load_json(gt_root / "existing-gt-audit.json")
    corpus_manifest_path = repo_root / "tools/corpus/fex-de/manifest.json"
    corpus_manifest = load_json(corpus_manifest_path)
    extractor = load_extractor(repo_root)

    require(manifest["totals"]["forms"] == len(manifest["forms"]) == 38, "GT manifest form count")
    coverage_by_id = {row["id"]: row for row in coverage["forms"]}
    summary_by_id = {row["id"]: row for row in metrics_summary["perForm"]}
    corpus_by_id = {row["id"]: row for row in corpus_manifest["entries"]}
    require(len(coverage_by_id) == 38 and len(summary_by_id) == 38, "coverage/summary form count")

    gt_manifest_sha = sha256_file(gt_root / "manifest.json")
    corpus_manifest_sha = sha256_file(corpus_manifest_path)
    require(gt_manifest_sha == coverage["artifact"]["manifestSha256"], "GT manifest SHA binding")
    require(corpus_manifest_sha == coverage["corpus"]["manifestSha256"], "corpus manifest SHA binding")

    verification_rows: list[dict[str, Any]] = []
    failed_rows: list[tuple[str, list[str]]] = []
    metric_docs: dict[str, dict[str, Any]] = {}
    path_by_id = {form["id"]: form["path"] for form in manifest["forms"]}
    for manifest_form in manifest["forms"]:
        form_id = manifest_form["id"]
        gt_path = gt_root / manifest_form["path"]
        document = load_json(gt_path)
        metric_path = gt_root / "metrics" / f"{form_id}.metrics.json"
        metric_doc = load_json(metric_path)
        metric_sha = sha256_file(metric_path)
        corpus_entry = corpus_by_id.get(form_id)
        host_pdf = None
        if args.check_host_pdfs and corpus_root and corpus_entry:
            host_pdf = corpus_root / corpus_entry["localPath"]
        row, failed = check_form(
            manifest_form,
            document,
            coverage_by_id[form_id],
            summary_by_id[form_id],
            metric_doc,
            metric_sha,
            gt_root,
            corpus_entry,
            extractor,
            host_pdf,
        )
        verification_rows.append(row)
        metric_docs[form_id] = metric_doc
        if failed:
            failed_rows.append((form_id, failed))

    require(not failed_rows, f"form checks failed: {failed_rows}")

    # Reconcile per-form metric values with the committed metrics summary.
    for form_id, metric_doc in metric_docs.items():
        summary_form = summary_by_id[form_id]
        require(
            metric_doc["gt"]["fieldCount"] == summary_form["gtFields"]
            and metric_doc["predictions"]["count"] == summary_form["predictions"]
            and metric_doc["matching"]["matchedPairs"] == summary_form["matched"]
            and abs(metric_doc["detection"]["typeAgnostic"]["precision"]["value"]
                    - summary_form["detectionTypeAgnostic"]["precision"]) < 1e-6
            and abs(metric_doc["detection"]["typeAgnostic"]["recall"]["value"]
                    - summary_form["detectionTypeAgnostic"]["recall"]) < 1e-6
            and abs(metric_doc["detection"]["typeAgnostic"]["f1"]
                    - summary_form["detectionTypeAgnostic"]["f1"]) < 1e-6,
            f"metrics-summary mismatch for {form_id}",
        )

    # Prediction records: one per scored form, exact suggestion count.
    prediction_counts: dict[str, int] = {}
    for run_dir, split in ((dev_run, "development"), (val_run, "validation")):
        for path in sorted((run_dir / "forms").glob("*.json")):
            record = load_json(path)
            form_id = record["form"]["id"]
            if form_id in path_by_id and manifest["forms"][[f["id"] for f in manifest["forms"]].index(form_id)]["split"] != split:
                raise VerificationError(f"{form_id} prediction split mismatch")
            prediction_counts[form_id] = len(record["content"]["suggestions"])
    for form_id, metric_doc in metric_docs.items():
        require(
            prediction_counts.get(form_id) == metric_doc["predictions"]["count"],
            f"prediction count mismatch for {form_id}",
        )

    # Split and family totals.
    form_meta = {
        form["id"]: {
            "family": form["family"],
            "split": form["split"],
            "pageCount": form["pageCount"],
            "fields": form["counts"]["paperFieldCount"],
        }
        for form in manifest["forms"]
    }
    per_form_metrics = []
    for form_id, metric_doc in metric_docs.items():
        gt_document = load_json(gt_root / path_by_id[form_id])
        prediction_dir = dev_run if form_meta[form_id]["split"] == "development" else val_run
        prediction_record = load_json(prediction_dir / "forms" / f"{form_id}.json")
        projections = rounded_metrics(metric_doc)
        projections["labelErrorSplit"] = label_error_split(
            gt_document["fields"], prediction_record["content"]["suggestions"]
        )
        per_form_metrics.append({"id": form_id, **form_meta[form_id], **projections})

    def label_budget(rows: list[dict[str, Any]]) -> dict[str, Any]:
        split = Counter()
        for row in rows:
            split.update(row["labelErrorSplit"])
        return {
            "matchedLabeled": split["matchedLabeled"],
            "correct": split["correct"],
            "wrongNormalizedClaim": split["wrongText"],
            "missingLabeledClaim": split["noClaim"],
            "totalIncorrect": split["matchedLabeled"] - split["correct"],
        }

    label_error_budget = {
        "all": label_budget(per_form_metrics),
        "families": {
            family: label_budget([row for row in per_form_metrics if row["family"] == family])
            for family in sorted({row["family"] for row in per_form_metrics})
        },
    }

    by_split: dict[str, dict[str, Any]] = {}
    by_family: dict[str, dict[str, Any]] = {}
    for split in ("development", "validation"):
        ids = [form_id for form_id, meta in form_meta.items() if meta["split"] == split]
        by_split[split] = {
            "forms": len(ids),
            "pages": sum(form_meta[form_id]["pageCount"] for form_id in ids),
            "fields": sum(form_meta[form_id]["fields"] for form_id in ids),
            "predictions": sum(metric_docs[form_id]["predictions"]["count"] for form_id in ids),
            "metrics": aggregate_metrics([metric_docs[form_id] for form_id in ids]),
        }
    for family in sorted({meta["family"] for meta in form_meta.values()}):
        ids = [form_id for form_id, meta in form_meta.items() if meta["family"] == family]
        by_family[family] = {
            "forms": len(ids),
            "splits": sorted({form_meta[form_id]["split"] for form_id in ids}),
            "pages": sum(form_meta[form_id]["pageCount"] for form_id in ids),
            "fields": sum(form_meta[form_id]["fields"] for form_id in ids),
            "predictions": sum(metric_docs[form_id]["predictions"]["count"] for form_id in ids),
            "metrics": aggregate_metrics([metric_docs[form_id] for form_id in ids]),
        }
    all_metrics = aggregate_metrics(list(metric_docs.values()))
    all_block = {
        "forms": len(metric_docs),
        "pages": sum(form_meta[form_id]["pageCount"] for form_id in metric_docs),
        "fields": sum(form_meta[form_id]["fields"] for form_id in metric_docs),
        "predictions": sum(metric_docs[form_id]["predictions"]["count"] for form_id in metric_docs),
        "metrics": all_metrics,
    }

    # Two GT fields are PDF signatures. The current detector has only text and
    # checkbox kinds, so a same-type match is impossible. They are kept in the
    # official 5,349-field denominator and reported explicitly; this block
    # shows the small sensitivity if an evaluator excludes them.
    signature_fields = sum(row["signatureFields"] for row in verification_rows)
    signature_matched = sum(
        row["count"]
        for metric_doc in metric_docs.values()
        for row in metric_doc["types"]["confusionMatrix"]
        if row["gtType"] == "signature"
    )

    def _rate(num: int, den: int) -> dict[str, Any]:
        return {"value": num / den if den else 0.0, "numerator": num, "denominator": den}

    def _prf(tp: int, fp: int, fn: int) -> dict[str, Any]:
        precision = tp / (tp + fp) if tp + fp else 0.0
        recall = tp / (tp + fn) if tp + fn else 0.0
        return {
            "tp": tp,
            "fp": fp,
            "fn": fn,
            "precision": _rate(tp, tp + fp),
            "recall": _rate(tp, tp + fn),
            "f1": 2 * precision * recall / (precision + recall) if precision + recall else 0.0,
        }

    signature_sensitivity = None
    if signature_fields and signature_matched == 0:
        gt_without = all_metrics["gtFields"] - signature_fields
        ta = all_metrics["detectionTypeAgnostic"]
        st = all_metrics["detectionSameType"]
        e2e = all_metrics["endToEndLabelRecall"]
        fc = all_metrics["fullyCorrect"]
        signature_sensitivity = {
            "signatureFields": signature_fields,
            "signatureFieldsMatched": signature_matched,
            "note": "The current detector has no signature kind. These GT fields are unmatched in the official total; excluding them changes only denominators.",
            "withoutSignatures": {
                "gtFields": gt_without,
                "detectionTypeAgnostic": _prf(ta["tp"], ta["fp"], ta["fn"] - signature_fields),
                "detectionSameType": _prf(st["tp"], st["fp"], st["fn"] - signature_fields),
                "endToEndLabelRecall": _rate(e2e["numerator"], e2e["denominator"] - signature_fields),
                "fullyCorrect": {
                    "count": fc["count"],
                    "rate": _rate(fc["count"], fc["rate"]["denominator"] - signature_fields),
                },
            },
        }

    # Reconcile aggregate metrics with metrics-summary.json.
    for family, block in by_family.items():
        reference = metrics_summary["families"][family]
        require(
            block["metrics"]["gtFields"] == reference["gtFields"]
            and block["metrics"]["predictions"] == reference["predictions"]
            and block["metrics"]["matched"] == reference["matched"]
            and abs(block["metrics"]["detectionTypeAgnostic"]["f1"]
                    - reference["detectionTypeAgnostic"]["f1"]) < 1e-6
            and abs(block["metrics"]["labelF1"] - reference["labelF1"]) < 1e-6
            and block["metrics"]["fullyCorrect"]["count"] == reference["fullyCorrect"]["count"],
            f"family aggregate mismatch for {family}",
        )
    reference_all = metrics_summary["allGtForms"]
    require(
        all_metrics["gtFields"] == reference_all["gtFields"]
        and all_metrics["predictions"] == reference_all["predictions"]
        and all_metrics["matched"] == reference_all["matched"]
        and abs(all_metrics["detectionTypeAgnostic"]["f1"] - reference_all["detectionTypeAgnostic"]["f1"]) < 1e-6
        and abs(all_metrics["labelF1"] - reference_all["labelF1"]) < 1e-6
        and all_metrics["fullyCorrect"]["count"] == reference_all["fullyCorrect"]["count"],
        "all-form aggregate mismatch",
    )

    # Missing 39th form: static PDF without AcroForm.
    missing_entry = corpus_by_id.get("justiz-insolvenzantrag")
    require(missing_entry is not None, "missing corpus entry justiz-insolvenzantrag")
    missing = {
        "id": "justiz-insolvenzantrag",
        "family": missing_entry["family"],
        "split": missing_entry["split"],
        "pageCount": missing_entry["pageCount"],
        "sourcePdfSha256": missing_entry["sha256"],
        "sizeBytes": missing_entry["sizeBytes"],
        "acroForm": missing_entry["acroForm"],
        "status": "not-scored",
        "reason": coverage["formsWithoutGt"][0]["reason"],
        "scoredForms": 38,
        "unscoredForms": 1,
        "unscoredPredictions": prediction_counts.get("justiz-insolvenzantrag", 0),
    }
    if args.check_missing_pdf and corpus_root:
        pdf_path = corpus_root / missing_entry["localPath"]
        if pdf_path.is_file():
            extracted = extractor.extract_document(pdf_path, repo_root / "tools/corpus/fex-de/manifest.json")
            missing["directExtraction"] = {
                "checked": True,
                "sourcePdfSha256": sha256_file(pdf_path),
                "pages": len(extracted["pages"]),
                "fields": extracted["counts"]["paperFieldCount"],
                "widgets": extracted["counts"]["widgetCount"],
                "excludedWidgets": len(extracted["excludedWidgets"]),
                "result": "empty-field-set",
            }
            require(missing["directExtraction"]["fields"] == 0, "missing form unexpectedly has fields")
        else:
            missing["directExtraction"] = {"checked": False, "reason": "host PDF not found"}
    else:
        missing["directExtraction"] = {
            "checked": False,
            "reason": "host PDF check not requested; coverage.json records the empty extraction",
        }

    # Fresh 3f87ecd run status, retained as provenance only.
    fresh_forms = fresh_run / "forms"
    fresh_summary = fresh_run / "summary.json"
    fresh_form_count = len(list(fresh_forms.glob("*.json"))) if fresh_forms.is_dir() else 0
    fresh_log = fresh_run / "integration.log"
    fresh_failure = None
    if fresh_log.is_file() and not fresh_summary.is_file():
        log_text = fresh_log.read_text(encoding="utf-8", errors="replace")[-8000:]
        if "Connecting to the VM Service timed out" in log_text:
            fresh_failure = "Connecting to the VM Service timed out"
        elif "Some tests failed" in log_text:
            fresh_failure = "integration test failed before writing form records"
    if fresh_summary.is_file() and fresh_form_count == 39:
        fresh_state = "complete"
    elif fresh_failure:
        fresh_state = "failed"
    else:
        fresh_state = "incomplete"
    fresh_status = {
        "path": str(fresh_run.relative_to(repo_root)) if fresh_run.is_relative_to(repo_root) else str(fresh_run),
        "head": "3f87ecd67dd6d903f6a7cff9be6d78e77593a97f",
        "formsPresent": fresh_form_count,
        "summaryPresent": fresh_summary.is_file(),
        "status": fresh_state,
        "failure": fresh_failure,
        "usedForMetrics": False,
        "note": "Existing scored predictions are the retained development and validation runs; the fresh 3f87ecd run was not used because it produced no form records.",
    }

    def run_provenance(run_dir: Path, split: str, expected_forms: int, head: str) -> dict[str, Any]:
        summary_path = run_dir / "summary.json"
        summary = load_json(summary_path) if summary_path.is_file() else None
        return {
            "split": split,
            "head": head,
            "path": str(run_dir.relative_to(repo_root)) if run_dir.is_relative_to(repo_root) else str(run_dir),
            "forms": expected_forms,
            "summaryPresent": summary is not None,
            "predictionsJsonSha256": sha256_file(run_dir / "predictions.json") if (run_dir / "predictions.json").is_file() else None,
            "summaryJsonSha256": sha256_file(summary_path) if summary_path.is_file() else None,
        }

    prior_holdout_forms = []
    for artifact in existing_gt_audit.get("artifacts", []):
        for prior_form in artifact.get("forms", []):
            if prior_form.get("split") == "holdout":
                prior_holdout_forms.append(
                    {
                        "id": prior_form["id"],
                        "family": prior_form["family"],
                        "fields": prior_form["fields"],
                        "gtSha256": prior_form["gtSha256"],
                        "sourcePdfSha256": prior_form["sourcePdfSha256"],
                        "artifact": "specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt",
                        "audit": "reports/fex-de/crossform-gt-2026-12-07/existing-gt-audit.json",
                    }
                )
    prior_holdout_fields = sum(item["fields"] for item in prior_holdout_forms)
    meldewesen_entries = [entry for entry in corpus_manifest["entries"] if entry["family"] == "meldewesen"]
    meldewesen_pages = sum(entry["pageCount"] for entry in meldewesen_entries)
    meldewesen_fields = sum(entry["acroForm"]["fieldCount"] for entry in meldewesen_entries)

    manifest_document = {
        "schemaVersion": "1.0.0",
        "kind": "fex-de-crossform-benchmark",
        "generatedOn": args.generated_on,
        "task": "xform-benchmark",
        "role": "worker",
        "baseline": {
            "commit": args.baseline_commit,
            "gtFreezeCommit": args.gt_freeze_commit,
            "productCodeChanged": False,
            "note": "Baseline main 3f87ecd. The scored prediction corpus was produced at 3a8b4a0 (validation) and f0685e8 (development, explicit recall=1, equivalent to 3a8b4a0 default). 3f87ecd adds OCR label hygiene in label_observation.dart only; the fresh 3f87ecd run failed before writing form records (VM Service timeout).",
            "retainedRuns": [
                run_provenance(dev_run, "development", 26, "f0685e86243eff8064139372026555756ff75010"),
                run_provenance(val_run, "validation", 13, "3a8b4a08ada8102b3bf31be19bba4f3d1748f00d"),
            ],
            "freshRun": fresh_status,
        },
        "gtArtifact": {
            "path": "reports/fex-de/crossform-gt-2026-12-07",
            "manifestSha256": gt_manifest_sha,
            "coverageSha256": sha256_file(gt_root / "coverage.json"),
            "metricsSummarySha256": sha256_file(gt_root / "metrics-summary.json"),
            "corpusManifestSha256": corpus_manifest_sha,
            "extractorVersion": manifest["extractorVersion"],
            "schemaVersion": manifest["schemaVersion"],
            "coordinateSpace": manifest["coordinateSpace"],
            "documents": 38,
            "fields": 5349,
            "formsWithoutGt": ["justiz-insolvenzantrag"],
        },
        "verification": {
            "status": "PASS",
            "documents": len(verification_rows),
            "documentsPassed": sum(1 for row in verification_rows if row["validation"] == "ok"),
            "checksPerDocument": max(row["checksTotal"] for row in verification_rows),
            "hostLocalPdfChecked": bool(args.check_host_pdfs),
            "totals": {
                "forms": len(verification_rows),
                "pages": sum(row["pageCount"] for row in verification_rows),
                "fields": sum(row["fields"] for row in verification_rows),
                "widgets": sum(row["widgets"] for row in verification_rows),
                "excludedWidgets": sum(row["excludedWidgets"] for row in verification_rows),
                "excludedByReason": dict(
                    sorted(sum((Counter(row["excludedByReason"]) for row in verification_rows), Counter()).items())
                ),
                "excludedByType": dict(
                    sorted(sum((Counter(row["excludedByType"]) for row in verification_rows), Counter()).items())
                ),
                "signatureFields": sum(row["signatureFields"] for row in verification_rows),
                "labelAssigned": sum(row["labelAssigned"] for row in verification_rows),
                "labelAmbiguous": sum(row["labelAmbiguous"] for row in verification_rows),
                "types": dict(sorted(sum((Counter(row["types"]) for row in verification_rows), Counter()).items())),
                "labelVerification": {
                    key: sum(row["labelVerification"][key] for row in verification_rows)
                    for key in LABEL_VERIFICATION
                },
                "verification": {
                    key: sum(row["verification"][key] for row in verification_rows)
                    for key in VERIFICATION
                },
            },
            "excludedWidgetsNote": "3 pushbuttons, 8 hidden text widgets and 10 calculation-helper text widgets. All 10 calculation helpers carry the Print annotation flag; they are excluded for calculation actions without independent fill semantics, not for invisibility.",
            "signatureNote": "2 GT signature fields in justiz-pkh-erklaerung are disclosed and unmatched; the current detector has only text and checkbox kinds.",
            "perForm": verification_rows,
            "missingForm": missing,
        },
        "splits": by_split,
        "families": by_family,
        "all": all_block,
        "labelErrorBudget": label_error_budget,
        "signatureSensitivity": signature_sensitivity,
        "perFormMetrics": sorted(per_form_metrics, key=lambda row: (row["family"], row["id"])),
        "metricDefinition": {
            "tool": "tools/metrics/field_metrics.dart",
            "matching": "same page; type-agnostic IoU >= 0.5; candidates sorted by IoU desc, GT order, prediction order; greedy one-to-one.",
            "detectionTypeAgnostic": "TP = matched pairs; FP = predictions - TP; FN = GT fields - TP.",
            "detectionSameType": "TP = matched pairs with equal type; FP = predictions - TP; FN = GT fields - TP.",
            "labelAccuracy": "normalized-correct claims / matched GT fields with label text. A matched labeled field without a claim counts as wrong.",
            "labelCoverage": "matched label-required GT fields with a claim / matched label-required GT fields.",
            "endToEndLabelRecall": "normalized-correct matched label-required GT fields / all label-required GT fields.",
            "labelPrecision": "normalized-correct claims / every prediction with a claim, including false detections.",
            "labelF1": "harmonic mean of label precision and end-to-end label recall.",
            "exactLabelMatch": "claims equal to the GT label after whitespace collapse only.",
            "normalizedLabelMatch": "claims equal after whitespace collapse, lowercase, ä/ö/ü/ß folding and punctuation-to-space normalization.",
            "typeAccuracy": "matched pairs with equal type / matched pairs.",
            "fullyCorrect": "matched + same type + (if labelRequired, normalized-correct label claim) / all GT fields.",
            "typeMapping": "corpus GT radio -> field GT checkbox; choice -> text; all other types unchanged.",
            "oraclePolicy": "The product recognition path never receives this GT or the PDF text layer. Scoring is post-hoc; no GT, label, type, threshold or scorer is used to generate predictions.",
        },
        "weakest": {
            "overall": [
                {
                    "rank": index + 1,
                    "id": row["id"],
                    "family": row["family"],
                    "fullyCorrect": row["fullyCorrect"]["rate"]["value"],
                    "detectionF1": row["detection"]["typeAgnostic"]["f1"],
                    "labelAccuracy": row["labels"]["accuracy"]["value"],
                    "reason": {
                        "justiz-mahnbescheid-nur": "45/56 predictions unmatched; 4 predictions merge 2-3 adjacent GT cells; 37/48 GT fields missing; 4/11 matched types wrong.",
                        "bafoeg-formblatt-7": "68/83 GT fields missing; only 31 predictions; 11/14 matched labels wrong; type accuracy 14/15.",
                        "bafoeg-formblatt-1": "189/235 GT fields missing; 20/45 verifiable labels wrong; type accuracy 46/46.",
                        "rente-v0100-kontenklaerung": "45/156 GT fields missing; 85/111 matched labels wrong; 28/111 matched types wrong.",
                        "rente-r0100-versichertenrente": "260/495 GT fields missing; 175/234 verifiable labels wrong; 197 matched checkbox cells.",
                        "rente-r0110-umwandlungsantrag": "190/380 GT fields missing; 143/190 matched labels wrong.",
                        "wohngeld-bayern-verdienstbescheinigung": "28/86 matched labeled fields have no claim and 39/58 verifiable claims are wrong; detection is strong (P 0.886, R 0.820).",
                        "bafoeg-formblatt-5": "18/21 GT fields missing; only 5 predictions; small denominator, all 3 matches fully correct.",
                        "bafoeg-formblatt-3": "83/127 GT fields missing; 24/44 matched labels wrong.",
                        "justiz-vollstreckungsauftrag-gv": "198/350 GT fields missing; 66/140 verifiable labels wrong and 16 matched labeled fields have no claim.",
                    }.get(row["id"], "See per-form metrics."),
                }
                for index, row in enumerate(
                    sorted(per_form_metrics, key=lambda item: item["fullyCorrect"]["rate"]["value"])[:10]
                )
            ],
            "families": {
                "weakestByF1": {
                    "family": min(by_family, key=lambda name: by_family[name]["metrics"]["detectionTypeAgnostic"]["f1"]),
                    "value": min(by_family[name]["metrics"]["detectionTypeAgnostic"]["f1"] for name in by_family),
                    "cause": "BAföG detection recall is 0.305: 571 of 822 GT fields are not proposed, so detection F1 is 0.409 despite 0.992 type accuracy on matched pairs.",
                },
                "weakestByEndToEnd": {
                    "family": min(by_family, key=lambda name: by_family[name]["metrics"]["fullyCorrect"]["rate"]["value"]),
                    "value": min(by_family[name]["metrics"]["fullyCorrect"]["rate"]["value"] for name in by_family),
                    "cause": "Rente has high detection precision (0.921) but only 0.520 recall and 0.246 label accuracy; 403 of 535 verifiable claims are wrong and 337 of those 403 share no normalized token with the GT label (token-set diagnostic, not a semantic classification).",
                },
                "weakestByTypeAccuracy": {
                    "family": min(by_family, key=lambda name: by_family[name]["metrics"]["typeAccuracy"]["value"]),
                    "value": min(by_family[name]["metrics"]["typeAccuracy"]["value"] for name in by_family),
                    "cause": "Justiz type accuracy is 0.840; 51 text fields are predicted multiline and 16 text fields number.",
                },
            },
            "perFamilyWorst": {
                family: sorted(
                    [
                        {
                            "id": row["id"],
                            "fullyCorrect": row["fullyCorrect"]["rate"]["value"],
                            "detectionF1": row["detection"]["typeAgnostic"]["f1"],
                            "labelAccuracy": row["labels"]["accuracy"]["value"],
                        }
                        for row in per_form_metrics
                        if row["family"] == family
                    ],
                    key=lambda item: item["fullyCorrect"],
                )[:3]
                for family in sorted(by_family)
            },
        },
        "holdout": {
            "developmentInspected": True,
            "validationInspected": True,
            "independentHoldoutExists": False,
            "statement": "All 26 development and 12 validation forms were inspected and scored. Validation is observed and therefore not a pristine holdout. No independent holdout exists for the five target families.",
            "existingCorpusHoldout": {
                "forms": 17,
                "families": ["auslaender", "elterngeld", "kindergeld", "meldewesen", "sozialhilfe"],
                "priorGtForms": len(prior_holdout_forms),
                "priorGtFields": prior_holdout_fields,
                "priorGt": prior_holdout_forms,
                "formsWithoutPriorGt": 17 - len(prior_holdout_forms),
                "sealedInProduct": True,
                "usedInResearchEvaluation": True,
                "audit": {
                    "priorAuditClaim": "reports/recognition-optimizer/FEX-DE-GT-AUDIT.md states that the two holdout forms were sealed and that no holdout data was used.",
                    "contradictingEvidence": [
                        "reports/recognition-optimizer/FEX-DE-GEOMETRY.md reports P/R/F1 for auslaender-aa-nationales-visum (154 fields) and kindergeld-kg1-antrag (92 fields) as part of a six-form cross-form suite.",
                        "tools/research/recognition_optimizer/recognition_optimizer/geometry/suite.py lists both holdout forms in that suite.",
                    ],
                    "conclusion": "The prior holdout GT was extracted and scored in research. The blanket 'no holdout data was used' claim is not supported as written. No evidence shows that it changed product extractor, label or recognition rules; the geometry report says the rules ran unchanged. A pristine holdout still cannot be claimed for these two forms.",
                },
                "note": "This benchmark does not score the corpus holdout. Two of its 17 forms already have extractor 1.2.0 field GT from the prior artifact and were evaluated in the geometry research report; they are contaminated for holdout purposes.",
            },
            "proposal": {
                "primary": {
                    "kind": "family-held-out",
                    "family": "meldewesen",
                    "forms": len(meldewesen_entries),
                    "pages": meldewesen_pages,
                    "acroFormFields": meldewesen_fields,
                    "formsDetail": [
                        {
                            "id": entry["id"],
                            "pages": entry["pageCount"],
                            "acroFormFields": entry["acroForm"]["fieldCount"],
                            "sourcePdfSha256": entry["sha256"],
                        }
                        for entry in meldewesen_entries
                    ],
                    "why": "No prior field GT in existing-gt-audit.json and no GT or recognition-report use beyond corpus metadata. The two forms are independent municipal templates (Berlin and Hamburg), and the whole family is unscored, so there is no near-duplicate edition split.",
                    "rule": "Extract GT with extractor 1.2.0 only after the benchmark and all rules are frozen; construct GT from primary document evidence without product predictions or labels; keep the family out of tuning; score once.",
                },
                "secondary": {
                    "kind": "additional-forms-or-editions",
                    "forms": 5,
                    "rule": "Collect five additional official forms, one per target family, whose source SHA-256 and edition date are not in the corpus. Verify availability first; if no distinct edition exists, do not substitute a re-download, page-range variant or minor typo edition. Candidates are BAföG Formblatt 1, Bürgergeld Hauptantrag, a Wohngeld Land edition not in the corpus, Rente R0100 and Justiz Beratungshilfe. No specific later edition is asserted.",
                    "noTuning": True,
                },
                "doNotTune": "Do not inspect GT or score the proposed holdout until the benchmark and all rules are frozen. Report one final score; no iterative tuning on holdout.",
            },
        },
        "limitations": [
            "The scored prediction corpus predates baseline 3f87ecd by the label-hygiene change in packages/feldexa_recognition/lib/src/label_observation.dart. Detection and matching are unaffected; label accuracy may improve on a fresh 3f87ecd run. The fresh run was incomplete when frozen.",
            "justiz-insolvenzantrag is a 32-page static PDF without AcroForm. The extractor found 0 printed tick-box squares, so its field set is empty and it is not scored; it contributes 1,416 unscored predictions.",
            "Product rectangles can include the printed label while GT is the widget or writing box, so detection rates are conservative.",
            "GT labels marked ambiguous are independent and verified against primary document evidence, but they depress normalized label accuracy.",
            "PDFs are host-local and not committed; source-edition verification used SHA-256 and size where the host corpus was available.",
            "No holdout was scored. Validation results are reported as observed measurements only.",
        ],
        "reproduction": {
            "verify_and_consolidate": "python3 reports/fex-de/crossform-benchmark-2026-12-07/harness/consolidate_benchmark.py",
            "host_pdf_checks": "FEX_DE_CORPUS_DIR=/path/to/corpus/fex-de python3 .../consolidate_benchmark.py --check-host-pdfs --check-missing-pdf",
            "official_metrics": "dart run tools/metrics/field_metrics.dart --run <run>/forms/<id>.json --gt <converted-field-gt-v1>.json --output <metrics>/<id>.metrics.json",
        },
    }

    native_probe_path = out_dir / "native-fields-probe.json"
    if native_probe_path.is_file():
        native_probe = load_json(native_probe_path)
        manifest_document["nativeFieldsProbe"] = {
            "path": "native-fields-probe.json",
            "harness": "reports/fex-de/crossform-benchmark-2026-12-07/harness/native_fields_probe.py",
            "productionPassesNativeFields": native_probe["productionWiring"]["productionPassesNativeFields"],
            "detectorSupportsNative": native_probe["productionWiring"]["detectorSupportsNative"],
            "validation": native_probe.get("validation"),
            "mask": native_probe["all"]["mask"],
            "native": native_probe["all"]["native"],
            "merged": native_probe["all"]["merged"],
            "finding": native_probe["finding"],
        }
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "manifest.json").write_text(
        json.dumps(manifest_document, ensure_ascii=False, indent=1, sort_keys=False) + "\n",
        encoding="utf-8",
    )
    (out_dir / "verification.json").write_text(
        json.dumps(
            {
                "schemaVersion": "1.0.0",
                "kind": "fex-de-crossform-benchmark-verification",
                "documents": verification_rows,
                "missingForm": missing,
                "summary": manifest_document["verification"]["totals"],
            },
            ensure_ascii=False,
            indent=1,
            sort_keys=False,
        )
        + "\n",
        encoding="utf-8",
    )
    print(
        f"verified {len(verification_rows)} GT documents, "
        f"{sum(row['fields'] for row in verification_rows)} fields; "
        f"all {max(row['checksTotal'] for row in verification_rows)} checks per document passed"
    )
    print(f"wrote {out_dir / 'manifest.json'}")
    print(f"wrote {out_dir / 'verification.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
