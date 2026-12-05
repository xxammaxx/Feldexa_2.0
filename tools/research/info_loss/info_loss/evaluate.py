"""Measure information loss on identical pages.

The evaluation compares three raster variants of the same rendered page:

* ``original`` - the plain render;
* ``mask`` - the existing production text mask (field interiors white);
* ``clean`` - a control raster with long thin ruling lines removed.

OCR is a diagnostic (Tesseract, English model, fixed settings). The independent
reference is the PDF text layer: Poppler word boxes for recall/CER and the GT
label spans measured from MuPDF char quads for label coverage. No product
prediction, no reference data and no GT rectangle is drawn into a raster or
given to OCR.
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Sequence

import numpy as np

from .model import PagePrimitives, Rect, TextToken, tokens_in_rect
from .textnorm import (
    cer,
    character_recall,
    exact_word_recall,
    fold_text,
    fold_words,
    fuzzy_word_recall,
)

LABEL_RECOVERED_RECALL = 0.80


@dataclass(frozen=True)
class VariantPage:
    variant: str
    page: PagePrimitives


def _gt_rect(rect: dict[str, Any]) -> Rect:
    if "xPt" in rect:
        return Rect(float(rect["xPt"]), float(rect["yPt"]), float(rect["widthPt"]), float(rect["heightPt"]))
    return Rect(float(rect["x"]), float(rect["y"]), float(rect["width"]), float(rect["height"]))


def _label_candidate(field: dict[str, Any]) -> dict[str, Any] | None:
    label = field.get("label")
    for candidate in field.get("labels", []):
        if candidate.get("text") == label:
            return candidate
    candidates = field.get("labels", [])
    return candidates[0] if candidates else None


def _label_spans(field: dict[str, Any]) -> list[tuple[str, Rect]]:
    candidate = _label_candidate(field)
    if candidate is None:
        return []
    spans = []
    for span in candidate.get("spans", []):
        text = span.get("text") or ""
        if text.strip():
            spans.append((text, _gt_rect(span["rect"])))
    if spans:
        return spans
    text = candidate.get("text") or field.get("label") or ""
    return [(text, _gt_rect(candidate["rect"]))] if text.strip() else []


def _tokens_in_spans(tokens: Sequence[TextToken], spans: Sequence[tuple[str, Rect]]) -> list[TextToken]:
    selected: list[TextToken] = []
    seen: set[int] = set()
    for token in tokens:
        center_x = token.rect.x + token.rect.width / 2
        center_y = token.rect.y + token.rect.height / 2
        for _, span in spans:
            if (
                span.x <= center_x <= span.right
                and span.y <= center_y <= span.bottom
            ):
                if id(token) not in seen:
                    selected.append(token)
                    seen.add(id(token))
                break
    return sorted(selected, key=lambda token: (token.line_index, token.order))


def _join_tokens(tokens: Sequence[TextToken]) -> str:
    return " ".join(token.text for token in tokens)


def _ocr_text(page: PagePrimitives) -> str:
    return " ".join(token.text for token in page.tokens)


def _ref_text(page: PagePrimitives) -> str:
    return " ".join(word for line in page.text_lines for word in line.words)


def _pixel_rect(rect: Rect, dpi: float) -> tuple[int, int, int, int]:
    return (
        int(np.floor(rect.x * dpi / 72.0)),
        int(np.floor(rect.y * dpi / 72.0)),
        int(np.ceil(rect.right * dpi / 72.0)),
        int(np.ceil(rect.bottom * dpi / 72.0)),
    )


def _retention(before: np.ndarray, after: np.ndarray, rect: Rect, dpi: float) -> float | None:
    x0, y0, x1, y1 = _pixel_rect(rect, dpi)
    x0 = max(0, x0); y0 = max(0, y0)
    x1 = min(before.shape[1], x1); y1 = min(before.shape[0], y1)
    if x1 <= x0 or y1 <= y0:
        return None
    original = before[y0:y1, x0:x1] < 128
    total = int(original.sum())
    if total < 5:
        return None
    kept = int((original & (after[y0:y1, x0:x1] < 128)).sum())
    return kept / total


def evaluate_variant_page(
    reference: PagePrimitives,
    candidate: PagePrimitives,
    gt_fields: Sequence[dict[str, Any]],
    detector_fields: Sequence[dict[str, Any]],
) -> dict[str, Any]:
    ref_words = fold_words(reference.words)
    hyp_words = fold_words(candidate.words)
    exact = exact_word_recall(ref_words, hyp_words)
    fuzzy, fuzzy_count = fuzzy_word_recall(ref_words, hyp_words)
    reference_text = fold_text(_ref_text(reference))
    page_cer = cer(reference_text, fold_text(_ocr_text(candidate)))
    field_rects = [_gt_rect(field["rect"]) for field in detector_fields]
    labels: list[dict[str, Any]] = []
    for field in gt_fields:
        if not field.get("label"):
            continue
        spans = _label_spans(field)
        tokens = _tokens_in_spans(candidate.tokens, spans)
        reference_label = fold_text(field["label"])
        hypothesis_label = fold_text(_join_tokens(tokens))
        recall = character_recall(reference_label, hypothesis_label)
        inside_any = None
        inside_fraction = 0.0
        for _, span in spans:
            for field_rect in field_rects:
                fraction = span.overlap_fraction(field_rect)
                if fraction > inside_fraction:
                    inside_fraction = fraction
        labels.append(
            {
                "fieldId": field.get("id"),
                "label": field.get("label"),
                "referenceChars": len(reference_label),
                "ocrChars": len(hypothesis_label),
                "charRecall": round(recall, 4),
                "positioned": bool(tokens),
                "recovered": bool(tokens) and recall >= LABEL_RECOVERED_RECALL,
                "insideDetectedFieldFraction": round(inside_fraction, 4),
                "insideDetectedField": inside_fraction >= 0.5,
                "ocrText": _join_tokens(tokens),
            }
        )
    total = len(labels)
    recovered = sum(1 for row in labels if row["recovered"])
    positioned = sum(1 for row in labels if row["positioned"])
    return {
        "pageIndex": reference.page_index,
        "referenceWords": len(ref_words),
        "referenceChars": len(reference_text),
        "ocrWords": len(hyp_words),
        "exactWordRecall": round(exact, 4),
        "fuzzyWordRecall": round(fuzzy, 4),
        "fuzzyMatches": fuzzy_count,
        "cer": round(page_cer, 4),
        "labels": labels,
        "labelCount": total,
        "labelsPositioned": positioned,
        "labelsRecovered": recovered,
        "labelCoverage": round(positioned / total, 4) if total else None,
        "labelRecovery": round(recovered / total, 4) if total else None,
    }


def summarise_variants(
    results: dict[str, list[dict[str, Any]]],
) -> dict[str, Any]:
    summary: dict[str, Any] = {}
    for variant, pages in results.items():
        ref_words = sum(page["referenceWords"] for page in pages)
        weighted_exact = (
            sum(page["exactWordRecall"] * page["referenceWords"] for page in pages) / ref_words
            if ref_words
            else 0.0
        )
        weighted_fuzzy = (
            sum(page["fuzzyWordRecall"] * page["referenceWords"] for page in pages) / ref_words
            if ref_words
            else 0.0
        )
        ref_chars = sum(page["referenceChars"] for page in pages)
        weighted_cer = (
            sum(page["cer"] * page["referenceChars"] for page in pages) / ref_chars
            if ref_chars
            else 0.0
        )
        labels = [row for page in pages for row in page["labels"]]
        summary[variant] = {
            "referenceWords": ref_words,
            "referenceChars": ref_chars,
            "exactWordRecall": round(weighted_exact, 4),
            "fuzzyWordRecall": round(weighted_fuzzy, 4),
            "cer": round(weighted_cer, 4),
            "pages": len(pages),
            "labelCount": len(labels),
            "labelsPositioned": sum(1 for row in labels if row["positioned"]),
            "labelsRecovered": sum(1 for row in labels if row["recovered"]),
            "labelCoverage": round(
                sum(1 for row in labels if row["positioned"]) / len(labels), 4
            ) if labels else None,
            "labelRecovery": round(
                sum(1 for row in labels if row["recovered"]) / len(labels), 4
            ) if labels else None,
        }
    return summary


def destroyed_text_tokens(
    reference: PagePrimitives,
    before: np.ndarray,
    after: np.ndarray,
    dpi: float,
    *,
    detector_fields: Sequence[dict[str, Any]] = (),
    max_retention: float = 0.10,
) -> list[dict[str, Any]]:
    """Reference tokens whose ink the variant removed.

    ``detector_fields`` is used only to name the field that covered the token;
    it is never fed into OCR or into the variant raster.
    """
    field_rects = [(field["id"], _gt_rect(field["rect"])) for field in detector_fields]
    rows: list[dict[str, Any]] = []
    for token in reference.tokens:
        retention = _retention(before, after, token.rect, dpi)
        if retention is None or retention > max_retention:
            continue
        owner = None
        for field_id, field_rect in field_rects:
            if token.rect.overlap_fraction(field_rect) >= 0.5:
                owner = field_id
                break
        rows.append(
            {
                "pageIndex": reference.page_index,
                "text": token.text,
                "rect": {
                    "x": round(token.rect.x, 2),
                    "y": round(token.rect.y, 2),
                    "width": round(token.rect.width, 2),
                    "height": round(token.rect.height, 2),
                },
                "inkRetention": round(retention, 4),
                "detectedFieldId": owner,
            }
        )
    return rows


def label_spans_inside_fields(
    gt_fields: Sequence[dict[str, Any]],
    detector_fields: Sequence[dict[str, Any]],
    *,
    min_fraction: float = 0.5,
) -> list[dict[str, Any]]:
    field_rects = [(field["id"], _gt_rect(field["rect"])) for field in detector_fields]
    rows: list[dict[str, Any]] = []
    for field in gt_fields:
        if not field.get("label"):
            continue
        for text, span in _label_spans(field):
            best_fraction = 0.0
            best_field = None
            for field_id, field_rect in field_rects:
                fraction = span.overlap_fraction(field_rect)
                if fraction > best_fraction:
                    best_fraction = fraction
                    best_field = field_id
            if best_fraction >= min_fraction:
                rows.append(
                    {
                        "fieldId": field.get("id"),
                        "label": field.get("label"),
                        "spanText": text,
                        "spanRect": {
                            "x": round(span.x, 2),
                            "y": round(span.y, 2),
                            "width": round(span.width, 2),
                            "height": round(span.height, 2),
                        },
                        "detectedFieldId": best_field,
                        "insideFraction": round(best_fraction, 4),
                    }
                )
    return rows
