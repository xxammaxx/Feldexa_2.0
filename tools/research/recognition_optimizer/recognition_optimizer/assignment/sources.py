"""Input sources for the assignment reference.

Text observations come from the PDF text layer (Poppler ``pdftotext
-bbox-layout``, the extractor already used by ``tools/metrics``); the reference
extraction contributes page geometry and vector rules, never text. A real OCR
control source (production ML Kit lines) is accepted through a corpus
prediction file for robustness checks.
"""
from __future__ import annotations

import json
import subprocess
import xml.etree.ElementTree as ElementTree
from pathlib import Path
from typing import Any, Iterable

from ..schema import Box, GtField, map_type
from .model import TextObservation
from .structure import PageStructure, rules_from_reference

_NS = {"x": "http://www.w3.org/1999/xhtml"}
_PAGE_SLACK = 6.0


def extract_text_layer(pdf: str | Path) -> list[TextObservation]:
    """PDF text-layer lines with text and boxes (Poppler, display points)."""
    completed = subprocess.run(
        ["pdftotext", "-bbox-layout", "-enc", "UTF-8", str(pdf), "-"],
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        raise RuntimeError(f"pdftotext failed: {completed.stderr.strip()}")
    root = ElementTree.fromstring(completed.stdout)
    observations: list[TextObservation] = []
    for page_index, page in enumerate(root.findall(".//x:page", _NS)):
        index = 0
        for line in page.findall(".//x:line", _NS):
            text = " ".join(
                (word.text or "").strip() for word in line.findall(".//x:word", _NS)
            ).strip()
            if not text:
                continue
            x0 = float(line.get("xMin", "0"))
            y0 = float(line.get("yMin", "0"))
            x1 = float(line.get("xMax", "0"))
            y1 = float(line.get("yMax", "0"))
            observations.append(
                TextObservation(
                    id=f"p{page_index + 1:02d}-line-{index + 1:03d}",
                    page_index=page_index,
                    index=index,
                    text=text,
                    box=Box(x0, y0, max(0.0, x1 - x0), max(0.0, y1 - y0)),
                    confidence=1.0,
                    source="pdf-text-layer",
                )
            )
            index += 1
    return observations


def observations_from_lines(
    page_index: int,
    lines: Iterable[dict[str, Any]],
    *,
    source: str,
    prefix: str = "line",
) -> list[TextObservation]:
    observations: list[TextObservation] = []
    for index, line in enumerate(lines):
        text = str(line.get("text", "")).strip()
        if not text:
            continue
        rect = line.get("rect") or {}
        observations.append(
            TextObservation(
                id=f"p{page_index + 1:02d}-{prefix}-{index + 1:03d}",
                page_index=page_index,
                index=index,
                text=text,
                box=Box(
                    float(rect.get("x", 0.0)),
                    float(rect.get("y", 0.0)),
                    float(rect.get("width", 0.0)),
                    float(rect.get("height", 0.0)),
                ),
                confidence=float(line.get("confidence", 1.0) or 0.0),
                source=source,
            )
        )
    return observations


def load_reference(path: str | Path) -> dict[str, Any]:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def structures_from_reference(reference: dict[str, Any]) -> dict[int, PageStructure]:
    pages = reference.get("vectors", {}).get("pages", [])
    return {
        int(page["page"]) - 1: PageStructure(rules_from_reference(reference, int(page["page"]) - 1))
        for page in pages
    }


def load_prediction(path: str | Path, form_id: str) -> dict[str, Any]:
    """Load one production run form from a bundle or a single-form document."""
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    single = data.get("form")
    if isinstance(single, dict) and str(single.get("id")) == form_id:
        return data
    for form in data.get("forms", []):
        if str(form.get("form", {}).get("id")) == form_id:
            return form
    raise KeyError(f"form {form_id!r} not found in {path}")


def ocr_control_observations(form_prediction: dict[str, Any]) -> list[TextObservation]:
    """Production ML Kit OCR lines that accompany a corpus prediction."""
    control = form_prediction.get("ocrControl") or {}
    page_index = int(control.get("pageIndex", 0))
    lines = control.get("lines") or []
    return observations_from_lines(
        page_index, lines, source="production-ocr-control", prefix="ocr"
    )


def production_fields(form_prediction: dict[str, Any]) -> list[GtField]:
    """Detected suggestion boxes as assignment fields (never as truth)."""
    fields: list[GtField] = []
    for suggestion in form_prediction.get("content", {}).get("suggestions", []):
        rect = suggestion["rect"]
        fields.append(
            GtField(
                id=str(suggestion["id"]),
                page_index=int(suggestion["pageIndex"]),
                box=Box(
                    float(rect["x"]), float(rect["y"]),
                    float(rect["width"]), float(rect["height"]),
                ),
                field_type=map_type(str(suggestion.get("proposedType", "text"))),
                label=suggestion.get("labelText"),
                label_required=True,
                label_verification="none",
                verification="unverified",
                group=None,
            )
        )
    return fields


def candidate_labels_from_gt(raw: dict[str, Any]) -> dict[str, list[str]]:
    """All recorded GT label candidates per field (evaluation only)."""
    result: dict[str, list[str]] = {}
    for field in raw.get("fields", []):
        texts: list[str] = []
        for candidate in field.get("labels") or []:
            text = candidate.get("text")
            if text and text not in texts:
                texts.append(text)
        if field.get("label") and field["label"] not in texts:
            texts.append(field["label"])
        result[str(field["id"])] = texts
    return result


def clamp_to_page(
    observations: Iterable[TextObservation], width: float, height: float
) -> list[TextObservation]:
    """Drop headings printed in a page margin/sideways column (rotation artefacts)."""
    kept = []
    for observation in observations:
        if (
            observation.box.x1 <= width + _PAGE_SLACK
            and observation.box.y1 <= height + _PAGE_SLACK
            and observation.box.x >= -_PAGE_SLACK
            and observation.box.y >= -_PAGE_SLACK
        ):
            kept.append(observation)
    return kept
