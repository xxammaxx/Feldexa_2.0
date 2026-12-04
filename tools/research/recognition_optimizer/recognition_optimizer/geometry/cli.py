"""Command-line entry point for the field-geometry research prototype.

Example:
    python -m recognition_optimizer.geometry.cli \
        --pdf /host/wohngeld.pdf --gt /host/wohngeld.json \
        --form-id wohngeld-bayern-mietzuschuss \
        --out-json reports/recognition-optimizer/FEX-DE-GEOMETRY.json

The command writes measurements only. It never modifies GT, product code or a
threshold in the production pipeline.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import platform
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any, Sequence

import cv2

from . import evaluate as evaluate_module
from . import pdf_geometry, raster, structure

__all__ = ["main", "run_case", "classify_predictions"]

SCHEMA_VERSION = 1
KIND = "rec-opt-geometry-research"


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _tool_versions() -> dict[str, str]:
    versions: dict[str, str] = {"python": platform.python_version()}
    for tool in ("mutool", "pdftotext", "pdftoppm", "pdfinfo"):
        if shutil.which(tool):
            versions[tool] = "present"
    return versions


def classify_predictions(
    findings: Sequence[dict],
    predictions: dict[str, Any],
    fields: Sequence[dict],
) -> dict[str, Any]:
    """Classify the diagnostics' field_geometry findings by structural direction.

    ``unmatched_gt`` uses the GT field's own structural cause. An
    ``unmatched_prediction`` is classified from its box alone: merged with
    several fields, an inset/offset copy of one field, or a spurious region.
    """
    suggestion_list = predictions.get("suggestions")
    if suggestion_list is None:
        suggestion_list = predictions.get("content", {}).get("suggestions", [])
    suggestion_by_id = {item["id"]: item for item in suggestion_list}
    field_by_id = {item["id"]: item for item in fields}
    counts: dict[str, int] = {}
    rows: list[dict[str, Any]] = []
    for finding in findings:
        if finding.get("primaryClass") != "field_geometry":
            continue
        if finding["kind"] == "unmatched_gt":
            field = field_by_id.get(finding["gtId"])
            cause = "unknown"
            if field is not None:
                # The GT cause is filled by the caller because it needs page
                # geometry; this branch is a fallback.
                cause = finding.get("gtCause", "unknown")
            rows.append({"kind": "unmatched_gt", "id": finding["gtId"], "cause": cause})
            counts[f"gt:{cause}"] = counts.get(f"gt:{cause}", 0) + 1
            continue
        suggestion = suggestion_by_id.get(finding.get("predictionId"))
        if suggestion is None:
            continue
        rect = suggestion["rect"]
        box = (rect["x"], rect["y"], rect["width"], rect["height"])
        page = suggestion["pageIndex"]
        overlaps = []
        for field in fields:
            if field["pageIndex"] != page:
                continue
            fb = structure.Box(field["rect"]["xPt"], field["rect"]["yPt"], field["rect"]["widthPt"], field["rect"]["heightPt"])
            score = structure.iou(box, fb)
            if score > 0.05:
                overlaps.append((score, field))
        overlaps.sort(key=lambda item: -item[0])
        area = max(1e-9, box[2] * box[3])
        if len([o for o in overlaps if o[0] >= 0.10]) >= 2:
            cause = "merged_component"
        elif overlaps:
            _, field = overlaps[0]
            field_area = max(1e-9, field["rect"]["widthPt"] * field["rect"]["heightPt"])
            if area < field_area * 0.60:
                cause = "box_inset_smaller_than_field"
            else:
                cause = "box_offset"
        else:
            aspect = max(box[2], box[3]) / max(1e-9, min(box[2], box[3]))
            if aspect >= 8.0:
                cause = "spurious_line_fragment"
            elif min(box[2], box[3]) <= 12.0 and aspect <= 1.6:
                cause = "spurious_glyph_like_square"
            else:
                cause = "spurious_whitespace_region"
        rows.append({"kind": "unmatched_prediction", "id": finding["predictionId"], "cause": cause})
        counts[f"prediction:{cause}"] = counts.get(f"prediction:{cause}", 0) + 1
    return {"counts": dict(sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))), "rows": rows}


def run_case(
    pdf_path: Path,
    gt_path: Path,
    form_id: str,
    dpi: float = 200.0,
    render_dir: Path | None = None,
    diagnostics_path: Path | None = None,
    predictions_path: Path | None = None,
) -> dict[str, Any]:
    """Measure one form. GT is read, never written."""
    gt = json.loads(gt_path.read_text())
    geometry = pdf_geometry.extract_pdf_geometry(pdf_path)
    temporary = None
    if render_dir is None:
        temporary = tempfile.TemporaryDirectory(prefix="rec-opt-geometry-")
        render_dir = Path(temporary.name)
    images = raster.render_pdf(pdf_path, render_dir, dpi)
    pages = []
    for index, page in enumerate(geometry.pages):
        image = cv2.imread(str(images[index]), cv2.IMREAD_GRAYSCALE)
        if image is None:
            raise RuntimeError(f"cannot read rendered page {images[index]}")
        pages.append((image, page.width_pt, page.height_pt, page.words))
    candidates = raster.detect_document_fields(pages)
    fields = gt.get("fields", [])
    classes = structure.classify_fields(fields, geometry)
    class_by_id = {item.field_id: item for item in classes}

    strict = evaluate_module.evaluate(candidates, fields, "strict")
    envelope = evaluate_module.evaluate(candidates, fields, "envelope")
    strict_matches = evaluate_module.match_candidates(candidates, fields, "strict")
    cause_stats = {}
    for cause in structure.CAUSES:
        hit, total = evaluate_module.cause_recall(classes, fields, strict_matches, cause)
        if total:
            cause_stats[cause] = {"matched": hit, "total": total, "recall": round(hit / total, 4)}

    by_type = {}
    matched_field_ids = {fields[match.field_index]["id"] for match in strict.matches}
    for field_type in ("text", "multiline", "checkbox", "radio"):
        subset = [field for field in fields if field["type"] == field_type]
        if not subset:
            continue
        hit = sum(1 for field in subset if field["id"] in matched_field_ids)
        by_type[field_type] = {"matched": hit, "total": len(subset), "recall": round(hit / len(subset), 4)}

    false_positive_surfaces: dict[str, int] = {}
    for index in strict.unmatched_candidates:
        surface = candidates[index].surface
        false_positive_surfaces[surface] = false_positive_surfaces.get(surface, 0) + 1

    result: dict[str, Any] = {
        "formId": form_id,
        "pdf": {"path": str(pdf_path), "sha256": _sha256(pdf_path), "pages": len(geometry.pages)},
        "gt": {"path": str(gt_path), "sha256": _sha256(gt_path), "fields": len(fields)},
        "detector": {"name": "recognition-optimizer-geometry-prototype", "version": "1", "dpi": dpi},
        "classification": {
            "counts": structure.cause_counts(classes),
            "fields": [
                {
                    "id": item.field_id,
                    "pageIndex": item.page_index,
                    "type": item.field_type,
                    "cause": item.cause,
                    "evidence": item.evidence,
                }
                for item in classes
            ],
        },
        "detection": {
            "candidates": len(candidates),
            "bySurface": {
                surface: sum(1 for candidate in candidates if candidate.surface == surface)
                for surface in sorted({candidate.surface for candidate in candidates})
            },
            "strict": {
                key: getattr(strict, key)
                for key in (
                    "candidates",
                    "fields",
                    "true_positive",
                    "precision",
                    "recall",
                    "f1",
                    "mean_iou",
                    "mean_coverage",
                    "mean_center_distance_pt",
                )
            },
            "envelope": {
                key: getattr(envelope, key)
                for key in (
                    "candidates",
                    "fields",
                    "true_positive",
                    "precision",
                    "recall",
                    "f1",
                    "mean_iou",
                    "mean_coverage",
                    "mean_center_distance_pt",
                )
            },
            "byType": by_type,
            "byCause": cause_stats,
            "falsePositiveSurfaces": dict(sorted(false_positive_surfaces.items())),
            "unmatchedGt": [
                {
                    "id": fields[index]["id"],
                    "pageIndex": fields[index]["pageIndex"],
                    "type": fields[index]["type"],
                    "cause": class_by_id[fields[index]["id"]].cause,
                }
                for index in strict.unmatched_fields
            ],
        },
    }
    if diagnostics_path is not None and predictions_path is not None:
        diagnostics = json.loads(diagnostics_path.read_text())
        predictions = json.loads(predictions_path.read_text())
        # Fill the GT cause for diagnostics rows before classifying.
        for finding in diagnostics.get("findings", []):
            if finding.get("gtId") in class_by_id:
                finding["gtCause"] = class_by_id[finding["gtId"]].cause
        result["diagnostics"] = classify_predictions(
            diagnostics.get("findings", []), predictions, fields
        )
        missing_all: list[dict[str, Any]] = []
        for finding in diagnostics.get("findings", []):
            if finding.get("kind") != "unmatched_gt":
                continue
            gt_id = finding.get("gtId")
            missing_all.append(
                {
                    "id": gt_id,
                    "pageIndex": finding.get("pageIndex"),
                    "primaryClass": finding.get("primaryClass"),
                    "cause": class_by_id[gt_id].cause if gt_id in class_by_id else "unknown",
                }
            )
        result["diagnostics"]["missingGtAll"] = missing_all
    if temporary is not None:
        temporary.cleanup()
    return result


def _markdown(result: dict[str, Any]) -> str:
    detection = result["detection"]
    lines = [
        f"# {result['formId']} — geometry prototype",
        "",
        f"- GT fields: {result['gt']['fields']}",
        f"- Candidates: {detection['candidates']}",
        f"- Strict IoU>=0.5: P {detection['strict']['precision']:.4f}, "
        f"R {detection['strict']['recall']:.4f}, F1 {detection['strict']['f1']:.4f}, "
        f"mean IoU {detection['strict']['mean_iou']:.4f}",
        f"- Envelope: P {detection['envelope']['precision']:.4f}, "
        f"R {detection['envelope']['recall']:.4f}, F1 {detection['envelope']['f1']:.4f}",
        "",
        "| Cause | Matched | Total | Recall |",
        "| --- | ---: | ---: | ---: |",
    ]
    for cause, stats in detection["byCause"].items():
        lines.append(f"| {cause} | {stats['matched']} | {stats['total']} | {stats['recall']:.3f} |")
    lines.append("")
    return "\n".join(lines)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", type=Path, required=True)
    parser.add_argument("--gt", type=Path, required=True)
    parser.add_argument("--form-id", required=True)
    parser.add_argument("--dpi", type=float, default=200.0)
    parser.add_argument("--render-dir", type=Path)
    parser.add_argument("--diagnostics", type=Path)
    parser.add_argument("--predictions", type=Path)
    parser.add_argument("--out-json", type=Path, required=True)
    parser.add_argument("--out-md", type=Path)
    args = parser.parse_args(argv)
    result = run_case(
        args.pdf,
        args.gt,
        args.form_id,
        dpi=args.dpi,
        render_dir=args.render_dir,
        diagnostics_path=args.diagnostics,
        predictions_path=args.predictions,
    )
    result["schemaVersion"] = SCHEMA_VERSION
    result["kind"] = KIND
    result["tools"] = _tool_versions()
    args.out_json.parent.mkdir(parents=True, exist_ok=True)
    args.out_json.write_text(json.dumps(result, indent=1, sort_keys=True) + "\n")
    if args.out_md:
        args.out_md.parent.mkdir(parents=True, exist_ok=True)
        args.out_md.write_text(_markdown(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
