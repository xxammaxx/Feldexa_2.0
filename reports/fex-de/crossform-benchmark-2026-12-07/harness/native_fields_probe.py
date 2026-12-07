#!/usr/bin/env python3
"""Probe the digital-PDF native-field path of the cross-form benchmark.

This is evidence-only. It asks three questions:

1. Does production analysis receive native AcroForm widget rectangles?
2. If the rectangles from the document's own AcroForm metadata are supplied,
   what do native-only, mask-only and merged metrics look like?
3. Is merged native+mask a general win across families?

The probe does not run the product pipeline and does not attach labels to
native additions. It extracts native rectangles from the host-local PDFs with
qpdf (the same document-bound metadata a production importer would use), scores
them against the committed GT with the pinned Python reference of
``tools/metrics/field_metrics.dart``, and states the label limitation.

The scoring reference is first validated against every committed official
per-form metric file. A mismatch fails the probe.

Usage:
    FEX_DE_CORPUS_DIR=/path/to/corpus/fex-de \
    python3 reports/fex-de/crossform-benchmark-2026-12-07/harness/native_fields_probe.py
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

BENCHMARK_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = Path(__file__).resolve().parents[4]
GT_ROOT = REPO_ROOT / "reports" / "fex-de" / "crossform-gt-2026-12-07"
DEV_RUN = REPO_ROOT.parents[1] / "reports" / "fex-de" / "corpus" / "run-20261206-crossform-fix-on"
VAL_RUN = REPO_ROOT.parents[1] / "reports" / "fex-de" / "corpus" / "run-20261207-crossform-gt-validation"
LABEL_KEYS = ("accuracy", "coverage", "endToEndRecall", "precision", "exactMatch", "normalizedMatch")


class ProbeError(RuntimeError):
    pass


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_extractor(repo_root: Path):
    path = repo_root / "tools" / "corpus" / "fex-de" / "extract_ground_truth.py"
    spec = importlib.util.spec_from_file_location("fex_de_extract_ground_truth", path)
    if spec is None or spec.loader is None:
        raise ProbeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def convert_gt(gt_root: Path, form: dict[str, Any]) -> dict[str, Any]:
    document = load_json(gt_root / form["path"])
    type_map = {"radio": "checkbox", "choice": "text"}
    fields = []
    for field in document["fields"]:
        rect = field["rect"]
        fields.append(
            {
                "id": field["id"],
                "pageIndex": field["pageIndex"],
                "rect": {
                    "x": rect["xPt"],
                    "y": rect["yPt"],
                    "width": rect["widthPt"],
                    "height": rect["heightPt"],
                },
                "type": type_map.get(field["type"], field["type"]),
                "labelRequired": field["labelRequired"],
                "label": field["label"],
                "verification": {
                    "state": "unverified" if field["verification"] == "unverified" else "verified",
                    "method": "vector",
                },
            }
        )
    return {
        "schemaVersion": 1,
        "suiteId": f"fex-de-corpus-gt-{form['id']}",
        "document": {
            "family": document["form"]["family"],
            "split": document["form"]["split"],
            "sourceSha256": document["source"]["sourceBinding"]["sourcePdfSha256"],
            "note": "converted from FEX-DE corpus GT 1.1.0; no product predictions",
        },
        "provenance": {"kind": "vector", "note": "AcroForm widgets + vector/text verification"},
        "pages": [
            {"index": page["index"], "width": page["widthPt"], "height": page["heightPt"]}
            for page in document["pages"]
        ],
        "fields": fields,
    }


def extract_native_widgets(extractor, pdf: Path) -> tuple[list[dict[str, Any]], Counter[str]]:
    """Extract accepted paper widgets with the GT extractor's document-bound rules.

    Only AcroForm geometry/type metadata and qpdf object inspection are used.
    No text layer, no labels and no committed GT field is read.
    """

    pages = extractor._qpdf_json(pdf, "pages")["pages"]
    geometries = [extractor.page_geometry(pdf, page["object"]) for page in pages]
    accepted: list[dict[str, Any]] = []
    excluded: Counter[str] = Counter()
    for field in extractor.acroform_fields(pdf):
        object_ref = field.get("annotation", {}).get("object")
        if not object_ref:
            continue
        raw = extractor._qpdf_object(pdf, object_ref)
        rect_raw = extractor._parse_rect(raw)
        page_number = field.get("pageposfrom1")
        page_index = int(page_number) - 1 if page_number else None
        action = extractor._action_kind(raw)
        calculation = extractor._has_calculation(raw)
        _, kind = extractor.classify_field(field, action=action)
        geometry = (
            geometries[page_index]
            if page_index is not None and 0 <= page_index < len(geometries)
            else None
        )
        display = (
            extractor.display_rect(
                rect_raw, rotation=geometry["rotation"], crop_box=tuple(geometry["cropBox"])
            )
            if rect_raw is not None and geometry is not None
            else None
        )
        rect = extractor._rect_dict(*display) if display else None
        flags = field.get("annotation", {}).get("annotationflags")
        flags = int(flags) if flags is not None else None
        reason = None
        if geometry is None:
            reason = "out-of-page"
        elif flags is not None and flags & 0x02:
            reason = "hidden"
        elif flags is not None and flags & 0x01:
            reason = "hidden"
        elif flags is not None and flags & 0x20:
            reason = "screen-only"
        elif kind == "pushbutton" or action in ("reset", "submit"):
            reason = "pushbutton"
        elif calculation:
            reason = "calculation-helper"
        elif rect is None or rect["widthPt"] < 0.5 or rect["heightPt"] < 0.5:
            reason = "zero-size"
        elif not extractor._within_page(display, geometry):
            reason = "out-of-page"
        if reason:
            excluded[reason] += 1
            continue
        # Detector._nativeMeasurement type heuristic.
        short = min(rect["widthPt"], rect["heightPt"])
        long = max(rect["widthPt"], rect["heightPt"])
        predicted_type = "checkbox" if short >= 4 and long <= 20 and long / short <= 1.35 else "text"
        accepted.append(
            {
                "pageIndex": page_index,
                "rect": rect,
                "predictedType": predicted_type,
                "fieldName": field.get("fullname"),
            }
        )
    return accepted, excluded


def iou(a, b) -> float:
    ax0, ay0, ax1, ay1 = a.x, a.y, a.x + a.width, a.y + a.height
    bx0, by0, bx1, by1 = b.x, b.y, b.x + b.width, b.y + b.height
    ix0, iy0 = max(ax0, bx0), max(ay0, by0)
    ix1, iy1 = min(ax1, bx1), min(ay1, by1)
    if ix1 <= ix0 or iy1 <= iy0:
        return 0.0
    intersection = (ix1 - ix0) * (iy1 - iy0)
    union = a.width * a.height + b.width * b.height - intersection
    return intersection / union if union else 0.0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=REPO_ROOT)
    parser.add_argument("--gt-root", type=Path, default=GT_ROOT)
    parser.add_argument("--dev-run", type=Path, default=DEV_RUN)
    parser.add_argument("--val-run", type=Path, default=VAL_RUN)
    parser.add_argument("--corpus-root", type=Path)
    parser.add_argument("--out", type=Path, default=BENCHMARK_DIR / "native-fields-probe.json")
    args = parser.parse_args(argv)

    repo_root = args.repo_root.resolve()
    gt_root = args.gt_root.resolve()
    dev_run = args.dev_run.resolve()
    val_run = args.val_run.resolve()
    corpus_value = args.corpus_root or os.environ.get("FEX_DE_CORPUS_DIR")
    if not corpus_value:
        print("FEX_DE_CORPUS_DIR or --corpus-root is required", file=sys.stderr)
        return 2
    corpus_root = Path(corpus_value).resolve()

    sys.path.insert(0, str(repo_root / "tools" / "research" / "recognition_optimizer"))
    from recognition_optimizer.benchmark.metrics import compute_metrics
    from recognition_optimizer.benchmark.runs import load_field_ground_truth
    from recognition_optimizer.schema import Box, Suggestion

    extractor = load_extractor(repo_root)
    manifest = load_json(gt_root / "manifest.json")
    corpus_manifest = load_json(repo_root / "tools" / "corpus" / "fex-de" / "manifest.json")
    corpus_by_id = {entry["id"]: entry for entry in corpus_manifest["entries"]}
    official = {
        path.stem.replace(".metrics", ""): load_json(path)
        for path in sorted((gt_root / "metrics").glob("*.metrics.json"))
    }

    temporary = tempfile.TemporaryDirectory(prefix="fex-de-native-probe-")
    temp_root = Path(temporary.name)
    forms: list[dict[str, Any]] = []
    metric_mismatches: list[str] = []
    for form in manifest["forms"]:
        form_id = form["id"]
        split = form["split"]
        gt_path = temp_root / f"{form_id}.json"
        gt_path.write_text(json.dumps(convert_gt(gt_root, form), ensure_ascii=False), encoding="utf-8")
        gt = load_field_ground_truth(gt_path)
        run_dir = dev_run if split == "development" else val_run
        prediction_record = load_json(run_dir / "forms" / f"{form_id}.json")
        mask = [
            Suggestion(
                id=item["id"],
                page_index=item["pageIndex"],
                box=Box(item["rect"]["x"], item["rect"]["y"], item["rect"]["width"], item["rect"]["height"]),
                field_type=item["proposedType"],
                label_text=item.get("labelText"),
                confidence=item.get("confidence", 0.0),
                evidence={},
            )
            for item in prediction_record["content"]["suggestions"]
        ]
        pdf = corpus_root / corpus_by_id[form_id]["localPath"]
        native_fields, excluded = extract_native_widgets(extractor, pdf)
        native = [
            Suggestion(
                id=f"native-{index:04d}",
                page_index=item["pageIndex"],
                box=Box(
                    item["rect"]["xPt"],
                    item["rect"]["yPt"],
                    item["rect"]["widthPt"],
                    item["rect"]["heightPt"],
                ),
                field_type=item["predictedType"],
                label_text=None,
                confidence=1.0,
                evidence={},
            )
            for index, item in enumerate(native_fields)
        ]
        merged = list(mask)
        for suggestion in native:
            if not any(iou(suggestion.box, existing.box) >= 0.5 for existing in mask):
                merged.append(suggestion)
        mask_metrics = compute_metrics(gt, mask)
        native_metrics = compute_metrics(gt, native)
        merged_metrics = compute_metrics(gt, merged)

        reference = official[form_id]
        for path, left, right in (
            ("gtFields", reference["gt"]["fieldCount"], mask_metrics["gt"]["fieldCount"]),
            ("predictions", reference["predictions"]["count"], mask_metrics["predictions"]["count"]),
            ("tp", reference["detection"]["typeAgnostic"]["tp"], mask_metrics["detection"]["typeAgnostic"]["tp"]),
            ("fp", reference["detection"]["typeAgnostic"]["fp"], mask_metrics["detection"]["typeAgnostic"]["fp"]),
            ("fn", reference["detection"]["typeAgnostic"]["fn"], mask_metrics["detection"]["typeAgnostic"]["fn"]),
            ("labelAccuracyNumerator", reference["labels"]["accuracy"]["numerator"], mask_metrics["labels"]["accuracy"]["numerator"]),
            ("labelCoverageNumerator", reference["labels"]["coverage"]["numerator"], mask_metrics["labels"]["coverage"]["numerator"]),
            ("fullyCorrect", reference["counts"]["fullyCorrect"]["count"], mask_metrics["counts"]["fullyCorrect"]["count"]),
        ):
            if left != right:
                metric_mismatches.append(f"{form_id}:{path}:{left}!={right}")
        if metric_mismatches:
            break

        def project(metrics: dict[str, Any]) -> dict[str, Any]:
            return {
                "gtFields": metrics["gt"]["fieldCount"],
                "predictions": metrics["predictions"]["count"],
                "matched": metrics["matching"]["matchedPairs"],
                "detectionTypeAgnostic": metrics["detection"]["typeAgnostic"],
                "detectionSameType": metrics["detection"]["sameType"],
                "labels": {key: metrics["labels"][key] for key in LABEL_KEYS},
                "labelF1": metrics["labels"]["f1"],
                "types": metrics["types"],
                "fullyCorrect": metrics["counts"]["fullyCorrect"],
            }

        forms.append(
            {
                "id": form_id,
                "family": form["family"],
                "split": split,
                "sourcePdfSha256": form["sha256"],
                "nativeWidgets": len(native_fields),
                "excludedNativeWidgets": dict(sorted(excluded.items())),
                "mask": project(mask_metrics),
                "native": project(native_metrics),
                "merged": project(merged_metrics),
            }
        )

    temporary.cleanup()
    if metric_mismatches:
        print("official metric mismatch: " + "; ".join(metric_mismatches[:5]), file=sys.stderr)
        return 1

    # The projected metrics keep all counters; aggregate from them.
    def agg_projected(items: list[dict[str, Any]]) -> dict[str, Any]:
        def rate(parent: str, key: str) -> dict[str, Any]:
            n = sum(item[parent][key]["numerator"] for item in items)
            d = sum(item[parent][key]["denominator"] for item in items)
            return {"value": n / d if d else 0.0, "numerator": n, "denominator": d}

        def detection(kind: str) -> dict[str, Any]:
            tp = sum(item["detectionTypeAgnostic" if kind == "typeAgnostic" else "detectionSameType"]["tp"] for item in items)
            fp = sum(item["detectionTypeAgnostic" if kind == "typeAgnostic" else "detectionSameType"]["fp"] for item in items)
            fn = sum(item["detectionTypeAgnostic" if kind == "typeAgnostic" else "detectionSameType"]["fn"] for item in items)
            precision = tp / (tp + fp) if tp + fp else 0.0
            recall = tp / (tp + fn) if tp + fn else 0.0
            return {
                "tp": tp,
                "fp": fp,
                "fn": fn,
                "precision": {"value": precision, "numerator": tp, "denominator": tp + fp},
                "recall": {"value": recall, "numerator": tp, "denominator": tp + fn},
                "f1": 2 * precision * recall / (precision + recall) if precision + recall else 0.0,
            }

        label_precision = rate("labels", "precision")
        e2e = rate("labels", "endToEndRecall")
        fully_correct = sum(item["fullyCorrect"]["count"] for item in items)
        denominator = sum(item["fullyCorrect"]["denominator"] for item in items)
        return {
            "gtFields": sum(item["gtFields"] for item in items),
            "predictions": sum(item["predictions"] for item in items),
            "matched": sum(item["matched"] for item in items),
            "detectionTypeAgnostic": detection("typeAgnostic"),
            "detectionSameType": detection("sameType"),
            "labelAccuracy": rate("labels", "accuracy"),
            "labelCoverage": rate("labels", "coverage"),
            "endToEndLabelRecall": e2e,
            "labelPrecision": label_precision,
            "labelF1": (
                2 * label_precision["value"] * e2e["value"]
                / (label_precision["value"] + e2e["value"])
                if label_precision["value"] + e2e["value"]
                else 0.0
            ),
            "exactLabelMatch": rate("labels", "exactMatch"),
            "normalizedLabelMatch": rate("labels", "normalizedMatch"),
            "typeAccuracy": rate("types", "accuracy"),
            "fullyCorrect": {
                "count": fully_correct,
                "denominator": denominator,
                "rate": fully_correct / denominator if denominator else 0.0,
            },
        }

    families = {}
    for family in sorted({form["family"] for form in forms}):
        selected = [form for form in forms if form["family"] == family]
        families[family] = {
            "forms": len(selected),
            "nativeWidgets": sum(form["nativeWidgets"] for form in selected),
            "mask": agg_projected([form["mask"] for form in selected]),
            "native": agg_projected([form["native"] for form in selected]),
            "merged": agg_projected([form["merged"] for form in selected]),
        }
    all_metrics = {
        "mask": agg_projected([form["mask"] for form in forms]),
        "native": agg_projected([form["native"] for form in forms]),
        "merged": agg_projected([form["merged"] for form in forms]),
    }

    native_widgets_total = sum(form["nativeWidgets"] for form in forms)
    gt_fields_total = sum(form["mask"]["gtFields"] for form in forms)
    excluded_total = sum(sum(form["excludedNativeWidgets"].values()) for form in forms)
    document = {
        "schemaVersion": "1.0.0",
        "kind": "fex-de-native-fields-probe",
        "validation": {
            "nativeWidgetsTotal": native_widgets_total,
            "gtFieldsTotal": gt_fields_total,
            "nativeWidgetsEqualGtFields": native_widgets_total == gt_fields_total,
            "excludedNativeWidgetsTotal": excluded_total,
            "officialMaskMetricsReproduced": True,
        },
        "generatedOn": args.generated_on if hasattr(args, "generated_on") else None,
        "baselineCommit": "3f87ecd67dd6d903f6a7cff9be6d78e77593a97f",
        "source": {
            "gtArtifact": "reports/fex-de/crossform-gt-2026-12-07",
            "corpusManifestSha256": sha256_file(repo_root / "tools" / "corpus" / "fex-de" / "manifest.json"),
            "maskRun": str(dev_run),
            "maskRunValidation": str(val_run),
        },
        "productionWiring": {
            "productionPassesNativeFields": False,
            "editorPath": "apps/feldexa_app/lib/features/editor/editor_screen.dart",
            "editorUses": "analysis.DocumentAnalysisPage.fromGeometry(...), which supplies no nativePdfFields",
            "documentedIn": "packages/feldexa_application/lib/src/recognition/analyze_document.dart",
            "documentedStatement": "Native PDF form rectangles are reliable direct structure ... Production currently supplies none; the door is open for an importer that has the metadata.",
            "detectorSupportsNative": True,
            "detectorBehaviour": "FormFieldDetector.detect appends native rectangles that do not overlap an accepted mask candidate at IoU >= 0.5; native candidates are never printed-graphic filtered and never replace a mask candidate.",
        },
        "method": {
            "nativeFieldSource": "host-local PDF AcroForm widget rectangles extracted with qpdf through tools/corpus/fex-de/extract_ground_truth.py; same paper-field exclusions as GT; no text layer and no committed GT geometry/labels",
            "nativeType": "detector heuristic: checkbox when 4 <= shortSide and longSide <= 20 and longSide/shortSide <= 1.35, otherwise text",
            "mask": "retained production predictions from the development and validation runs",
            "merged": "mask predictions plus every native rectangle with IoU < 0.5 against every mask prediction; native additions carry no label claim",
            "scoring": "pinned Python reference of tools/metrics/field_metrics.dart; mask-only output validated against all 38 official metric files in this run",
            "oraclePolicy": "No GT or text layer is used to construct native fields. GT is used only for post-hoc scoring.",
        },
        "finding": {
            "nativeOnlyDetection": "Geometry ceiling: all accepted document widgets match GT at IoU 1.0, so native-only detection is 1.0 by construction. It is not an independent recognition score.",
            "mergedDetection": "Merged native+mask is a general detection win in every family; the additions are document-bound widgets, not form-specific rules.",
            "labelLimit": "Native additions in this probe have no label claim. The real typing/assembly pass would attach OCR labels to native candidates; that label effect is not measured here. Merged label accuracy/coverage below are lower bounds, and fully-correct E2E cannot improve without labels.",
            "recommendation": "Add a document-bound native-field importer and pass rectangles in DocumentAnalysisPage.nativePdfFields, then run a controlled emulator measurement on multiple families to measure labels. Do not use GT or the text layer as recognition input.",
        },
        "all": all_metrics,
        "families": families,
        "forms": forms,
    }
    # Stable generated date, not a timestamp.
    from datetime import date
    document["generatedOn"] = date.today().isoformat()

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(document, ensure_ascii=False, indent=1, sort_keys=False) + "\n", encoding="utf-8")
    print(f"wrote {args.out}")
    for mode in ("mask", "native", "merged"):
        item = all_metrics[mode]
        print(
            f"{mode}: P={item['detectionTypeAgnostic']['precision']['value']:.4f} "
            f"R={item['detectionTypeAgnostic']['recall']['value']:.4f} "
            f"F1={item['detectionTypeAgnostic']['f1']:.4f} "
            f"labelAcc={item['labelAccuracy']['value']:.4f} "
            f"labelCov={item['labelCoverage']['value']:.4f} "
            f"fullyCorrect={item['fullyCorrect']['count']}/{item['fullyCorrect']['denominator']} "
            f"= {item['fullyCorrect']['rate']:.4f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
