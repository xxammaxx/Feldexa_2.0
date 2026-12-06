#!/usr/bin/env python3
"""Reproduce the table-cell recall reconstruction experiment (lab only).

The production detector misses writing areas inside framed cells that carry an
in-cell caption: the printed label splits the white interior and the large-field
filter rejects the whole cell. The raster prototype reconstructs the blank
writing band below a printed caption. This driver measures a gated fusion of
production candidates and reconstructed bands against the v3 reference.

No product code, scorer, threshold or GT is modified. Host-local PDF/GT only.

Usage (from the repo root, lab venv):
  tools/research/recognition_optimizer/.venv/bin/python \
    tools/research/recognition_optimizer/tools/table_recall_lab.py \
    --pdf <Wohngeldantrag.pdf> --gt <field-gt-v3.json> \
    --run <wohngeld-analysis.json> --out /tmp/table-recall.json \
    [--words-source pdf|ocr] [--graph]

The GT file is the v3 field reference (rect x/y/width/height). The run file is
the production analysis JSON. `--words-source ocr` rebuilds the caption/field
text evidence from the production `ocrDiagnostics` lines instead of the PDF text
layer; the default stays `pdf` so the prior result remains reproducible.

Every run also measures a text-role gate over the OCR lines: a single-word
header over a band at least eight line heights tall is a box/column label, not
a field caption. The gate is evidence only; nothing is activated.

`--graph` additionally runs the assignment lab on the fused fields and reports
canonical-primary label correctness as a separate diagnostic (never mixed with
the official metric).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import statistics
import sys
from collections import Counter
from pathlib import Path

import cv2

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.assignment.blocks import build_blocks  # noqa: E402
from recognition_optimizer.assignment.model import TextObservation  # noqa: E402
from recognition_optimizer.assignment.text import (  # noqa: E402
    canonical_text,
    is_heading_like,
    word_count,
)
from recognition_optimizer.geometry import pdf_geometry, raster  # noqa: E402
from recognition_optimizer.geometry.pdf_geometry import Word  # noqa: E402
from recognition_optimizer.geometry.structure import Box  # noqa: E402
from recognition_optimizer.schema import Box as FieldBox  # noqa: E402

TABLE_BLANK_RATIO = 0.55
MULTILINE_BLANK_RATIO = 0.50

# Lab text-role constants. Roles mirror the product caption thresholds: a
# short noun phrase (<= 4 words) is a header candidate, a long line is prose.
HEADER_MAX_WORDS = 4
INSTRUCTION_MIN_WORDS = 8
INSTRUCTION_MIN_CHARS = 90
TALL_BAND_LINE_RATIOS = 8.0
OCR_UNIT_WORDS = frozenset({"euro", "eur", "€", "cent"})
OCR_UNIT_STOP_WORDS = frozenset(
    {"in", "ca", "circa", "angabe", "bitte", "der", "die", "das", "und", "pro", "je", "zu", "von"}
)


def iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    ix = max(0.0, min(ax + aw, bx + bw) - max(ax, bx))
    iy = max(0.0, min(ay + ah, by + bh) - max(ay, by))
    inter = ix * iy
    union = aw * ah + bw * bh - inter
    return inter / union if union else 0.0


def gt_box(field: dict) -> tuple[float, float, float, float]:
    rect = field["rect"]
    return (
        rect.get("xPt", rect.get("x", 0.0)),
        rect.get("yPt", rect.get("y", 0.0)),
        rect.get("widthPt", rect.get("width", 0.0)),
        rect.get("heightPt", rect.get("height", 0.0)),
    )


def production_boxes(suggestions: list[dict]) -> dict[int, list[tuple[float, float, float, float]]]:
    boxes: dict[int, list[tuple[float, float, float, float]]] = {}
    for item in suggestions:
        rect = item["rect"]
        boxes.setdefault(item["pageIndex"], []).append(
            (rect["x"], rect["y"], rect["width"], rect["height"])
        )
    return boxes


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load_ocr_words(run: dict) -> list[list[Word]]:
    """Production OCR control lines as page word boxes (rects are points)."""
    diagnostics = run.get("ocrDiagnostics") or {}
    pages = diagnostics.get("pages") or []
    if not pages:
        raise SystemExit("run has no ocrDiagnostics.pages; --words-source ocr needs the control OCR")
    ordered = sorted(pages, key=lambda item: int(item["pageIndex"]))
    words: list[list[Word]] = []
    for expected, page in enumerate(ordered):
        if int(page["pageIndex"]) != expected:
            raise SystemExit(
                f"ocrDiagnostics page order gap: expected {expected}, got {page['pageIndex']}"
            )
        page_words: list[Word] = []
        for line in page.get("lines", []):
            rect = line["rect"]
            page_words.append(
                Word(
                    x0=float(rect["x"]),
                    y0=float(rect["y"]),
                    x1=float(rect["x"]) + float(rect["width"]),
                    y1=float(rect["y"]) + float(rect["height"]),
                    text=str(line.get("text", "")),
                )
            )
        words.append(page_words)
    return words


def ocr_observations(run: dict) -> list[TextObservation]:
    """One TextObservation per production OCR control line."""
    pages = (run.get("ocrDiagnostics") or {}).get("pages") or []
    observations: list[TextObservation] = []
    for page in sorted(pages, key=lambda item: int(item["pageIndex"])):
        page_index = int(page["pageIndex"])
        for index, line in enumerate(page.get("lines", [])):
            rect = line["rect"]
            observations.append(
                TextObservation(
                    id=f"ocr-{page_index}-{index:04d}",
                    page_index=page_index,
                    index=index,
                    text=str(line.get("text", "")),
                    box=FieldBox(
                        float(rect["x"]),
                        float(rect["y"]),
                        float(rect["width"]),
                        float(rect["height"]),
                    ),
                    confidence=float(line.get("confidence", 1.0)),
                    source="ocr-control",
                )
            )
    return observations


def is_unit_annotation(text: str) -> bool:
    """Pure unit/currency annotation (`Euro`, `- in Euro -`, `in €`)."""
    tokens = [part for part in re.split(r"[^a-z0-9²€]+", canonical_text(text)) if part]
    if not tokens:
        return False
    has_unit = False
    for token in tokens:
        if token in OCR_UNIT_WORDS:
            has_unit = True
        elif token not in OCR_UNIT_STOP_WORDS:
            return False
    return has_unit


def classify_text_role(text: str) -> str:
    """Lab role of one OCR caption block: unit, instruction, header, caption."""
    value = text.strip()
    if not value:
        return "none"
    if is_unit_annotation(value):
        return "unit"
    count = word_count(value)
    if count >= INSTRUCTION_MIN_WORDS or (
        len(value) >= INSTRUCTION_MIN_CHARS and count >= 5
    ):
        return "instruction"
    if is_heading_like(value):
        return "header" if count <= HEADER_MAX_WORDS else "caption"
    return "caption"


def block_line_height(block) -> float:
    heights = [line.box.height for line in block.lines if line.box.height > 0]
    return statistics.median(heights) if heights else 0.0


def caption_block_for(candidate, blocks):
    """Closest OCR caption block above the band or at its top edge."""
    cx, cy, cw, _ch = candidate.as_tuple()
    best = None
    best_distance = float("inf")
    for block in blocks:
        if block.page_index != candidate.page_index:
            continue
        overlap = max(0.0, min(cx + cw, block.box.x1) - max(cx, block.box.x))
        if overlap < 0.25 * min(cw, block.box.width):
            continue
        above = cy - block.box.y1
        if -0.6 * block.box.height <= above <= 0.9 * block.box.height and above < best_distance:
            best, best_distance = block, above
        inside = block.box.y - cy
        if -0.5 * block.box.height <= inside <= 0.9 * block.box.height and inside < best_distance:
            best, best_distance = block, inside
    return best


def gate_role(candidate, block, strict_unit: bool = False) -> tuple[bool, str, str]:
    """Text-role gate. Returns (keep, reason, role).

    Conservative: a single-word header over a band at least eight caption line
    heights tall is a box/column label, not a field caption. Unit annotations
    stay trustworthy value evidence. Strict-unit additionally rejects every
    unit-only candidate (measured for its true-reconstruction cost).
    """
    if block is None:
        return True, "no-caption", "none"
    role = classify_text_role(block.text)
    if role == "unit":
        return (False, "unit-only", role) if strict_unit else (True, "unit-evidence", role)
    if role == "header":
        line_height = block_line_height(block)
        ratio = candidate.h / line_height if line_height > 0 else 0.0
        if word_count(block.text) <= 1 and ratio >= TALL_BAND_LINE_RATIOS:
            return False, "single-word-header-over-tall-band", role
    return True, role, role


def match_candidate(candidate, fields: list[dict]):
    """Best v3 field at IoU >= 0.5 with the same kind; returns (field, iou)."""
    best = None
    best_iou = 0.0
    for field in fields:
        if field["pageIndex"] != candidate.page_index:
            continue
        if candidate.kind == "checkbox" and field["type"] not in ("checkbox", "radio"):
            continue
        if candidate.kind == "text" and field["type"] in ("checkbox", "radio"):
            continue
        score = iou(candidate.as_tuple(), gt_box(field))
        if score > best_iou:
            best_iou, best = score, field
    return best, best_iou


def metric_block(tp: int, predictions: int, total: int) -> dict:
    fp = predictions - tp
    fn = total - tp
    recall = tp / total if total else 0.0
    precision = tp / predictions if predictions else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    return {
        "predictions": predictions,
        "tp": tp,
        "fp": fp,
        "fn": fn,
        "recall": round(recall, 6),
        "precision": round(precision, 6),
        "f1": round(f1, 6),
    }


def gated_additions(candidates, production) -> list:
    """Prior gated fusion: production IoU drop, then table-cell/multiline ratio."""
    additions = []
    for candidate in candidates:
        same = production.get(candidate.page_index, [])
        if any(iou(candidate.as_tuple(), box) >= 0.5 for box in same):
            continue
        cell_h = float(candidate.evidence.get("cell_h", 0.0))
        if cell_h <= 0:
            continue
        ratio = candidate.h / cell_h
        if candidate.surface == "table_cell" and ratio >= TABLE_BLANK_RATIO:
            additions.append(candidate)
        elif candidate.surface == "multiline" and ratio >= MULTILINE_BLANK_RATIO:
            additions.append(candidate)
    return additions


def evaluate_additions(additions, fields, base_tp: int, base_pred: int) -> dict:
    matched = 0
    recovered: set[str] = set()
    false_additions = []
    for candidate in additions:
        best, best_iou = match_candidate(candidate, fields)
        if best_iou >= 0.5:
            matched += 1
            recovered.add(best["id"])
        else:
            false_additions.append((candidate, best, best_iou))
    return {
        "additions": len(additions),
        "matched": matched,
        "false": len(false_additions),
        "recovered": len(recovered),
        "recoveredIds": sorted(recovered),
        "fused": metric_block(base_tp + matched, base_pred + len(additions), len(fields)),
        "falseAdditions": [
            {
                "page": candidate.page_index,
                "surface": candidate.surface,
                "rect": {
                    "x": round(candidate.x, 2),
                    "y": round(candidate.y, 2),
                    "width": round(candidate.w, 2),
                    "height": round(candidate.h, 2),
                },
                "blankRatio": round(
                    candidate.h / float(candidate.evidence.get("cell_h", 1.0)), 3
                ),
                "nearestGt": best["id"] if best else None,
                "nearestIou": round(best_iou, 3),
            }
            for candidate, best, best_iou in false_additions
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--gt", required=True)
    parser.add_argument("--run", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--dpi", type=float, default=200.0)
    parser.add_argument("--words-source", choices=("pdf", "ocr"), default="pdf")
    parser.add_argument("--graph", action="store_true")
    args = parser.parse_args()

    pdf = Path(args.pdf)
    gt_path = Path(args.gt)
    run_path = Path(args.run)
    gt = json.loads(gt_path.read_text(encoding="utf-8"))
    fields = gt["fields"]
    run = json.loads(run_path.read_text(encoding="utf-8"))
    suggestions = run["content"]["suggestions"]
    production = production_boxes(suggestions)
    base_tp = sum(
        1
        for field in fields
        if any(
            iou(gt_box(field), box) >= 0.5
            for box in production.get(field["pageIndex"], [])
        )
    )
    base_pred = len(suggestions)

    geometry = pdf_geometry.extract_pdf_geometry(pdf)
    pngs = raster.render_pdf(pdf, Path(args.out).with_suffix(".pages"), dpi=args.dpi)
    gray_pages = [cv2.imread(str(png), cv2.IMREAD_GRAYSCALE) for png in pngs]
    if len(gray_pages) != len(geometry.pages):
        raise SystemExit(f"rendered {len(gray_pages)} pages but geometry has {len(geometry.pages)}")
    pdf_words = [page.words for page in geometry.pages]
    ocr_words = None
    try:
        ocr_words = load_ocr_words(run)
    except SystemExit:
        if args.words_source == "ocr":
            raise
    if ocr_words is not None and len(ocr_words) != len(gray_pages):
        raise SystemExit(
            f"ocrDiagnostics has {len(ocr_words)} pages but the raster has {len(gray_pages)}"
        )

    config = raster.DetectorConfig(dpi=args.dpi)

    def detect_for(words_per_page):
        pages = [
            (
                gray_pages[index],
                geometry.pages[index].width_pt,
                geometry.pages[index].height_pt,
                words_per_page[index],
            )
            for index in range(len(gray_pages))
        ]
        return raster.detect_document_fields(pages, config=config)

    pdf_candidates = detect_for(pdf_words)
    pdf_additions = gated_additions(pdf_candidates, production)
    pdf_evaluation = evaluate_additions(pdf_additions, fields, base_tp, base_pred)

    ocr_candidates = detect_for(ocr_words) if ocr_words is not None else None
    ocr_additions = (
        gated_additions(ocr_candidates, production) if ocr_candidates is not None else []
    )
    ocr_evaluation = (
        evaluate_additions(ocr_additions, fields, base_tp, base_pred)
        if ocr_candidates is not None
        else None
    )

    source = args.words_source
    candidates = ocr_candidates if source == "ocr" else pdf_candidates
    additions = ocr_additions if source == "ocr" else pdf_additions
    evaluation = ocr_evaluation if source == "ocr" else pdf_evaluation

    observations = ocr_observations(run) if ocr_words is not None else []
    blocks = build_blocks(observations)
    rows = []
    for candidate in additions:
        block = caption_block_for(candidate, blocks)
        keep, reason, role = gate_role(candidate, block)
        keep_strict, reason_strict, _role = gate_role(candidate, block, strict_unit=True)
        best, best_iou = match_candidate(candidate, fields)
        line_height = block_line_height(block) if block is not None else 0.0
        rows.append(
            {
                "page": candidate.page_index,
                "surface": candidate.surface,
                "rect": {
                    "x": round(candidate.x, 2),
                    "y": round(candidate.y, 2),
                    "width": round(candidate.w, 2),
                    "height": round(candidate.h, 2),
                },
                "blankRatio": round(
                    candidate.h / float(candidate.evidence.get("cell_h", 1.0)), 3
                ),
                "matched": best_iou >= 0.5,
                "gtId": best["id"] if best_iou >= 0.5 else None,
                "nearestGt": best["id"] if best else None,
                "nearestIou": round(best_iou, 3),
                "role": role,
                "blockText": block.text if block is not None else None,
                "blockLines": len(block.lines) if block is not None else 0,
                "blockLineHeight": round(line_height, 2),
                "bandLineRatio": round(candidate.h / line_height, 2)
                if line_height > 0
                else None,
                "gate": {
                    "conservative": {"keep": keep, "reason": reason},
                    "strictUnit": {"keep": keep_strict, "reason": reason_strict},
                },
            }
        )

    conservative_indices = [
        index for index, row in enumerate(rows) if row["gate"]["conservative"]["keep"]
    ]
    strict_indices = [
        index for index, row in enumerate(rows) if row["gate"]["strictUnit"]["keep"]
    ]
    conservative_evaluation = evaluate_additions(
        [additions[index] for index in conservative_indices], fields, base_tp, base_pred
    )
    strict_evaluation = evaluate_additions(
        [additions[index] for index in strict_indices], fields, base_tp, base_pred
    )

    raw_ids = set(evaluation["recoveredIds"])
    conservative_ids = set(conservative_evaluation["recoveredIds"])
    strict_ids = set(strict_evaluation["recoveredIds"])

    def removed_false(indices):
        return [
            {
                "page": rows[index]["page"],
                "surface": rows[index]["surface"],
                "rect": rows[index]["rect"],
                "role": rows[index]["role"],
                "reason": rows[index]["gate"]["conservative"]["reason"],
                "nearestGt": rows[index]["nearestGt"],
                "nearestIou": rows[index]["nearestIou"],
            }
            for index, row in enumerate(rows)
            if index not in indices and not row["matched"]
        ]

    text_role_gate = {
        "source": "ocrDiagnostics.pages[*].lines",
        "description": (
            "Caption blocks are the deterministic OCR line groups from the "
            "assignment lab. A single-word header over a band at least "
            f"{TALL_BAND_LINE_RATIOS:g} caption line heights tall is treated as a "
            "box/column label, not a field caption. Unit annotations remain "
            "trustworthy value evidence. Strict-unit is measured separately for "
            "its true-reconstruction cost."
        ),
        "constants": {
            "headerMaxWords": HEADER_MAX_WORDS,
            "instructionMinWords": INSTRUCTION_MIN_WORDS,
            "instructionMinChars": INSTRUCTION_MIN_CHARS,
            "tallBandLineRatios": TALL_BAND_LINE_RATIOS,
        },
        "roles": dict(Counter(row["role"] for row in rows)),
        "additions": rows,
        "variants": {
            "off": {
                "kept": len(additions),
                "removedAdditions": 0,
                "removedFalse": 0,
                "removedTrue": [],
                "fused": evaluation["fused"],
            },
            "conservative": {
                "kept": len(conservative_indices),
                "removedAdditions": len(additions) - len(conservative_indices),
                "removedFalse": len(removed_false(conservative_indices)),
                "removedTrue": sorted(raw_ids - conservative_ids),
                "removedFalseDetails": removed_false(conservative_indices),
                "fused": conservative_evaluation["fused"],
            },
            "strict-unit": {
                "kept": len(strict_indices),
                "removedAdditions": len(additions) - len(strict_indices),
                "removedFalse": sum(
                    1
                    for index, row in enumerate(rows)
                    if index not in strict_indices and not row["matched"]
                ),
                "removedTrue": sorted(raw_ids - strict_ids),
                "fused": strict_evaluation["fused"],
            },
        },
    }

    word_source_comparison = None
    if ocr_evaluation is not None:
        def source_summary(evaluation, candidate_count):
            return {
                "candidates": candidate_count,
                "additions": evaluation["additions"],
                "matched": evaluation["matched"],
                "false": evaluation["false"],
                "recovered": evaluation["recovered"],
                "fused": evaluation["fused"],
            }

        word_source_comparison = {
            "pdfTextLayer": source_summary(pdf_evaluation, len(pdf_candidates)),
            "ocrDiagnostics": source_summary(ocr_evaluation, len(ocr_candidates)),
            "delta": {
                "additions": ocr_evaluation["additions"] - pdf_evaluation["additions"],
                "matched": ocr_evaluation["matched"] - pdf_evaluation["matched"],
                "false": ocr_evaluation["false"] - pdf_evaluation["false"],
                "recallPp": round(
                    (ocr_evaluation["fused"]["recall"] - pdf_evaluation["fused"]["recall"])
                    * 100.0,
                    4,
                ),
                "precisionPp": round(
                    (ocr_evaluation["fused"]["precision"] - pdf_evaluation["fused"]["precision"])
                    * 100.0,
                    4,
                ),
                "f1Pp": round(
                    (ocr_evaluation["fused"]["f1"] - pdf_evaluation["fused"]["f1"]) * 100.0,
                    4,
                ),
            },
        }

    report = {
        "schemaVersion": 1,
        "task": "FEX-DE-RECALL-OCR-WORDS",
        "labOnly": True,
        "wordSource": source,
        "inputs": {
            "pdf": str(pdf),
            "pdfSha256": sha256_file(pdf),
            "run": str(run_path),
            "runSha256": sha256_file(run_path),
            "gt": str(gt_path),
            "gtSha256": sha256_file(gt_path),
            "fields": len(fields),
            "ocrDiagnostics": {
                "dpi": (run.get("ocrDiagnostics") or {}).get("dpi"),
                "source": (run.get("ocrDiagnostics") or {}).get("source"),
                "pages": len(ocr_words) if ocr_words is not None else 0,
                "linesPerPage": [len(page) for page in ocr_words] if ocr_words else [],
                "lines": sum(len(page) for page in ocr_words) if ocr_words else 0,
            },
        },
        "production": metric_block(base_tp, base_pred, len(fields)),
        "reconstruction": {
            "additions": evaluation["additions"],
            "matched": evaluation["matched"],
            "false": evaluation["false"],
            "recovered": evaluation["recovered"],
            "recoveredIds": evaluation["recoveredIds"],
            "surfaces": dict(Counter(candidate.surface for candidate in additions)),
            "falseAdditions": [row for row in rows if not row["matched"]],
        },
        "fused": evaluation["fused"],
        "textRoleGate": text_role_gate,
        "wordSourceComparison": word_source_comparison,
    }

    if args.graph:
        from recognition_optimizer.assignment.global_solver import solve_document
        from recognition_optimizer.assignment.sources import extract_text_layer, production_fields
        from recognition_optimizer.schema import GtField, map_type

        base_fields = production_fields(run)
        fused_fields = list(base_fields)
        for index, candidate in enumerate(additions):
            fused_fields.append(
                GtField(
                    id=f"rec_p{candidate.page_index}_{index:03d}",
                    page_index=candidate.page_index,
                    box=FieldBox(candidate.x, candidate.y, candidate.w, candidate.h),
                    field_type=map_type("text"),
                    label=None,
                    label_required=True,
                    label_verification="none",
                    verification="unverified",
                    group=None,
                )
            )
        observations_text = extract_text_layer(pdf)

        def solve(assign_fields):
            result = solve_document(
                "labe", "pdf-text-layer", assign_fields, observations_text, None
            ).as_dict()
            return {
                row["fieldId"]: row for page in result["pages"] for row in page["assignments"]
            }

        def label_counts(assignments):
            assigned = correct = 0
            for field in fields:
                best = None
                best_iou = 0.0
                for row in assignments.values():
                    if row["pageIndex"] != field["pageIndex"]:
                        continue
                    rect = row["rect"]
                    score = iou(
                        gt_box(field),
                        (rect["x"], rect["y"], rect["width"], rect["height"]),
                    )
                    if score > best_iou:
                        best_iou, best = score, row
                if best_iou < 0.5 or not best.get("label"):
                    continue
                assigned += 1
                if canonical_text(best["label"]) == canonical_text(field.get("label")):
                    correct += 1
            return assigned, correct

        base_assigned, base_correct = label_counts(solve(base_fields))
        fused_assigned, fused_correct = label_counts(solve(fused_fields))
        report["graphDiagnostic"] = {
            "normalizer": "canonical_text (lab diagnostic, not the official metric)",
            "base": {"assigned": base_assigned, "correct": base_correct},
            "fused": {"assigned": fused_assigned, "correct": fused_correct},
        }

    Path(args.out).write_text(json.dumps(report, indent=1), encoding="utf-8")
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
