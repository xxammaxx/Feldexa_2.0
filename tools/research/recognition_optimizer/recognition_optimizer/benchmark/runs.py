"""Deterministic loaders for prediction runs, field GT and OCR control.

Three run shapes are accepted:

* the T403 Wohngeld run (``suiteId`` + ``content.suggestions`` + ``ocrControl``),
* the FEX-DE corpus form prediction (``form``/``source`` + ``content``), and
* a flat document (``suggestions`` + optional ``ocrControl``).

The loader keeps input order because the official matcher breaks ties by
prediction-file order. Unknown or malformed prediction entries fail closed.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from ..io import load_corpus_gt
from ..schema import (
    Box, GtDocument, GtField, OcrLine, OcrWord, PageInfo, Suggestion, map_type,
)

FIELD_TYPES = ("text", "number", "date", "checkbox", "multiline", "signature")
PROVENANCE_KINDS = ("manual", "vector", "synthetic")


class InputError(ValueError):
    """Raised when a benchmark input is malformed (fail closed)."""


@dataclass(frozen=True)
class TextLine:
    page_index: int
    box: Box
    text: str


@dataclass(frozen=True)
class Timing:
    import_ms: float | None = None
    analysis_ms: float | None = None
    production_analysis_ms: float | None = None
    ocr_control_ms: float | None = None
    total_ms: float | None = None


@dataclass(frozen=True)
class Memory:
    before_resident_bytes: int | None = None
    before_peak_bytes: int | None = None
    after_resident_bytes: int | None = None
    after_peak_bytes: int | None = None


@dataclass
class PredictionRun:
    """A production or lab prediction file in a normalized shape."""

    path_label: str
    suite_id: str
    source_sha256: str | None
    form_id: str | None
    family: str | None
    split: str | None
    evidence_class: str | None
    pages: list[PageInfo]
    predictions: list[Suggestion]
    ocr_page_index: int | None
    ocr_lines: list[OcrLine]
    timing: Timing | None = None
    memory: Memory | None = None

    def sha256(self) -> str:
        return hashlib.sha256(self.path_label.encode("utf-8")).hexdigest()


@dataclass
class FieldGroundTruth:
    document: GtDocument
    gt_fields: list[GtField]
    text_lines: list[TextLine]
    gt_sha256: str
    source_shape: str
    note: str | None = None
    provenance_kind: str = "vector"
    document_note: str | None = None


def _read_json(path: str | Path) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise InputError(f"input not found: {Path(path).name}") from error
    except json.JSONDecodeError as error:
        raise InputError(f"input is not valid JSON: {Path(path).name}") from error


def _sha256_of_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _number(value: Any, path: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise InputError(f"{path} must be a number")
    return float(value)


def _box(raw: Any, path: str) -> Box:
    if not isinstance(raw, dict):
        raise InputError(f"{path} must be an object")
    if "xPt" in raw:
        return Box(
            _number(raw["xPt"], f"{path}.xPt"),
            _number(raw["yPt"], f"{path}.yPt"),
            _number(raw["widthPt"], f"{path}.widthPt"),
            _number(raw["heightPt"], f"{path}.heightPt"),
        )
    for key in ("x", "y", "width", "height"):
        if key not in raw:
            raise InputError(f"{path}.{key} is missing")
    return Box(
        _number(raw["x"], f"{path}.x"),
        _number(raw["y"], f"{path}.y"),
        _number(raw["width"], f"{path}.width"),
        _number(raw["height"], f"{path}.height"),
    )


def _pages(raw_pages: Any) -> list[PageInfo]:
    if not isinstance(raw_pages, list):
        raise InputError("pages must be a list")
    pages: list[PageInfo] = []
    seen: set[int] = set()
    for index, raw in enumerate(raw_pages):
        if not isinstance(raw, dict):
            raise InputError(f"pages[{index}] must be an object")
        page_index = raw.get("index")
        if not isinstance(page_index, int) or isinstance(page_index, bool) or page_index < 0:
            raise InputError(f"pages[{index}].index must be a non-negative integer")
        if page_index in seen:
            raise InputError(f"duplicate page index {page_index}")
        seen.add(page_index)
        geometry = raw.get("geometry") or {}
        crop = geometry.get("cropBox") or {}
        width = crop.get("width", raw.get("widthPt", raw.get("width")))
        height = crop.get("height", raw.get("heightPt", raw.get("height")))
        if width is None:
            width = (geometry.get("mediaBox") or {}).get("width", 0.0)
        if height is None:
            height = (geometry.get("mediaBox") or {}).get("height", 0.0)
        pages.append(PageInfo(page_index, _number(width, f"pages[{index}].width"),
                              _number(height, f"pages[{index}].height")))
    return pages


def _suggestion(raw: Any, path: str) -> Suggestion:
    if not isinstance(raw, dict):
        raise InputError(f"{path} must be an object")
    try:
        suggestion_id = str(raw["id"])
        page_index = int(raw["pageIndex"])
        box = _box(raw["rect"], f"{path}.rect")
        label = raw.get("labelText")
        if label is not None and not isinstance(label, str):
            raise InputError(f"{path}.labelText must be a string or null")
        return Suggestion(
            id=suggestion_id,
            page_index=page_index,
            box=box,
            field_type=str(raw.get("proposedType", "text")),
            label_text=label,
            confidence=float(raw.get("confidence", 0.0)),
            evidence=dict(raw.get("evidence") or {}),
        )
    except KeyError as error:
        raise InputError(f"{path}.{error.args[0]} is missing") from error


def _ocr(raw: Any) -> tuple[int | None, list[OcrLine]]:
    if raw is None:
        return None, []
    if not isinstance(raw, dict):
        raise InputError("ocrControl must be an object")
    page_index = raw.get("pageIndex")
    if page_index is not None and (
        not isinstance(page_index, int) or isinstance(page_index, bool) or page_index < 0
    ):
        raise InputError("ocrControl.pageIndex must be a non-negative integer")
    lines: list[OcrLine] = []
    raw_lines = raw.get("lines") or []
    if not isinstance(raw_lines, list):
        raise InputError("ocrControl.lines must be a list")
    for index, item in enumerate(raw_lines):
        if not isinstance(item, dict):
            raise InputError(f"ocrControl.lines[{index}] must be an object")
        words: list[OcrWord] = []
        for word_index, raw_word in enumerate(item.get("words") or []):
            if not isinstance(raw_word, dict):
                raise InputError(
                    f"ocrControl.lines[{index}].words[{word_index}] must be an object")
            words.append(OcrWord(
                str(raw_word.get("text", "")),
                _box(raw_word.get("rect"), f"ocrControl.lines[{index}].words[{word_index}].rect"),
                float(raw_word.get("confidence", 0.0)),
            ))
        lines.append(OcrLine(
            str(item.get("text", "")),
            _box(item.get("rect"), f"ocrControl.lines[{index}].rect"),
            float(item.get("confidence", 0.0)),
            words,
        ))
    return page_index, lines


def _timing(raw: Any) -> Timing | None:
    if not isinstance(raw, dict) or not raw:
        return None
    def get(name: str) -> float | None:
        value = raw.get(name)
        return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None
    return Timing(get("importMs"), get("analysisMs"), get("productionAnalysisMs"),
                  get("ocrControlMs"), get("totalMs"))


def _memory(raw: Any) -> Memory | None:
    if not isinstance(raw, dict) or not raw:
        return None
    before = raw.get("before") or {}
    after = raw.get("after") or {}
    def get(block: dict, key: str) -> int | None:
        value = block.get(key)
        return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None
    return Memory(
        get(before, "residentBytes"), get(before, "peakResidentBytes"),
        get(after, "residentBytes"), get(after, "peakResidentBytes"),
    )


def load_prediction_run(path: str | Path) -> PredictionRun:
    """Load one run file; never infer truth, only observations."""
    path = Path(path)
    data = _read_json(path)
    if not isinstance(data, dict):
        raise InputError("run must be a JSON object")
    content = data.get("content")
    run_kind = "unknown"
    form_id = family = split = source_sha = suite_id = None
    if isinstance(content, dict) and isinstance(content.get("suggestions"), list):
        raw_suggestions = content["suggestions"]
        raw_pages = content.get("pages", [])
        form = data.get("form")
        if isinstance(form, dict):
            run_kind = "corpus-form"
            form_id = str(form.get("id")) if form.get("id") is not None else None
            family = str(form.get("family")) if form.get("family") is not None else None
            split = str(form.get("split")) if form.get("split") is not None else None
            source = data.get("source")
            if isinstance(source, dict) and source.get("sha256"):
                source_sha = str(source["sha256"])
            suite_id = form_id
        else:
            run_kind = "t403-run"
            suite_id = str(data.get("suiteId", ""))
            if data.get("fixtureSha256"):
                source_sha = str(data["fixtureSha256"])
    elif isinstance(data.get("suggestions"), list):
        run_kind = "flat"
        raw_suggestions = data["suggestions"]
        raw_pages = data.get("pages", [])
        suite_id = str(data.get("suiteId", ""))
        if data.get("sourceSha256"):
            source_sha = str(data["sourceSha256"])
    else:
        raise InputError("run has no content.suggestions or suggestions list")

    pages = _pages(raw_pages)
    declarations = {page.index for page in pages}
    predictions: list[Suggestion] = []
    seen_ids: set[str] = set()
    for index, raw in enumerate(raw_suggestions):
        suggestion = _suggestion(raw, f"suggestions[{index}]")
        if suggestion.id in seen_ids:
            raise InputError(f"duplicate suggestion id {suggestion.id}")
        seen_ids.add(suggestion.id)
        if declarations and suggestion.page_index not in declarations:
            raise InputError(f"suggestions[{index}].pageIndex {suggestion.page_index} "
                             "has no page declaration")
        predictions.append(suggestion)
    ocr_page_index, ocr_lines = _ocr(data.get("ocrControl"))
    return PredictionRun(
        path_label=path.name,
        suite_id=suite_id or "",
        source_sha256=source_sha,
        form_id=form_id,
        family=family,
        split=split,
        evidence_class=str(data.get("evidenceClass")) if data.get("evidenceClass") else None,
        pages=pages,
        predictions=predictions,
        ocr_page_index=ocr_page_index,
        ocr_lines=ocr_lines,
        timing=_timing(data.get("timing")),
        memory=_memory(data.get("memory")),
    )


def _field_gt_v1(root: dict[str, Any], path: Path) -> FieldGroundTruth:
    for forbidden in ("suggestions", "predictions", "run"):
        if forbidden in root:
            raise InputError(f"GT must not embed product output (key {forbidden!r})")
    if root.get("schemaVersion") != 1:
        raise InputError("GT schemaVersion must be 1")
    document = root.get("document")
    if not isinstance(document, dict):
        raise InputError("GT document must be an object")
    for key in ("family", "split", "sourceSha256"):
        if not isinstance(document.get(key), str) or not document[key]:
            raise InputError(f"GT document.{key} must be a non-empty string")
    provenance = root.get("provenance")
    if not isinstance(provenance, dict) or provenance.get("kind") not in PROVENANCE_KINDS:
        raise InputError("GT provenance.kind must be manual, vector or synthetic")
    pages_raw = root.get("pages")
    if not isinstance(pages_raw, list) or not pages_raw:
        raise InputError("GT pages must be a non-empty list")
    pages: list[PageInfo] = []
    declared: set[int] = set()
    for index, raw in enumerate(pages_raw):
        if not isinstance(raw, dict):
            raise InputError(f"GT pages[{index}] must be an object")
        page_index = raw.get("index")
        if not isinstance(page_index, int) or isinstance(page_index, bool) or page_index < 0:
            raise InputError(f"GT pages[{index}].index must be a non-negative integer")
        if page_index in declared:
            raise InputError(f"GT duplicate page index {page_index}")
        declared.add(page_index)
        pages.append(PageInfo(page_index, _number(raw.get("width"), f"GT pages[{index}].width"),
                              _number(raw.get("height"), f"GT pages[{index}].height")))
    text_lines: list[TextLine] = []
    raw_lines = root.get("textLines") or []
    if not isinstance(raw_lines, list):
        raise InputError("GT textLines must be a list")
    for index, raw in enumerate(raw_lines):
        if not isinstance(raw, dict):
            raise InputError(f"GT textLines[{index}] must be an object")
        page_index = raw.get("pageIndex")
        if page_index not in declared:
            raise InputError(f"GT textLines[{index}].pageIndex is not declared")
        text_lines.append(TextLine(page_index, _box(raw.get("rect"), f"GT textLines[{index}].rect"),
                                   str(raw.get("text", ""))))
    fields_raw = root.get("fields")
    if not isinstance(fields_raw, list):
        raise InputError("GT fields must be a list")
    fields: list[GtField] = []
    ids: set[str] = set()
    for index, raw in enumerate(fields_raw):
        if not isinstance(raw, dict):
            raise InputError(f"GT fields[{index}] must be an object")
        field_id = raw.get("id")
        if not isinstance(field_id, str) or not field_id or field_id in ids:
            raise InputError(f"GT fields[{index}].id must be unique and non-empty")
        ids.add(field_id)
        page_index = raw.get("pageIndex")
        if page_index not in declared:
            raise InputError(f"GT fields[{index}].pageIndex is not declared")
        field_type = str(raw.get("type"))
        if field_type not in FIELD_TYPES:
            raise InputError(f"GT fields[{index}].type is unknown")
        label_required = raw.get("labelRequired")
        if not isinstance(label_required, bool):
            raise InputError(f"GT fields[{index}].labelRequired must be a boolean")
        label = raw.get("label")
        if label is not None and not isinstance(label, str):
            raise InputError(f"GT fields[{index}].label must be a string or null")
        if label_required and label is None and "label" not in raw:
            raise InputError(f"GT fields[{index}] needs an explicit label (null allowed)")
        verification = raw.get("verification")
        if not isinstance(verification, dict):
            raise InputError(f"GT fields[{index}].verification must be an object")
        state = verification.get("state")
        if state not in ("verified", "unverified"):
            raise InputError(f"GT fields[{index}].verification.state is invalid")
        method = verification.get("method")
        if method not in ("manual", "vector", "synthetic"):
            raise InputError(f"GT fields[{index}].verification.method is invalid")
        fields.append(GtField(
            id=field_id, page_index=int(page_index),
            box=_box(raw.get("rect"), f"GT fields[{index}].rect"),
            field_type=field_type, label=label, label_required=label_required,
            label_verification=state, verification=state,
            group=raw.get("rowGroup"),
        ))
    suite_id = root.get("suiteId")
    if not isinstance(suite_id, str) or not suite_id:
        raise InputError("GT suiteId must be a non-empty string")
    gt_document = GtDocument(
        suite_id=suite_id, family=str(document["family"]), split=str(document["split"]),
        source_sha256=str(document["sourceSha256"]), pages=pages, fields=fields,
    )
    sha = _sha256_of_file(path)
    return FieldGroundTruth(gt_document, list(fields), text_lines, sha, "field-gt-v1",
                            provenance.get("note"), str(provenance["kind"]),
                            document.get("note"))


def load_field_ground_truth(path: str | Path) -> FieldGroundTruth:
    """Load field GT v1 or FEX-DE corpus GT 1.1.0."""
    path = Path(path)
    data = _read_json(path)
    if not isinstance(data, dict):
        raise InputError("GT must be a JSON object")
    if data.get("kind") == "fex-de-field-ground-truth" or (
        isinstance(data.get("form"), dict) and isinstance(data.get("fields"), list)
        and "schemaVersion" not in data
    ):
        document = load_corpus_gt(path)
        fields = []
        for raw in data.get("fields", []):
            label = raw.get("label")
            if raw.get("labelVerification") == "none":
                label = None
            fields.append(GtField(
                id=str(raw["id"]), page_index=int(raw["pageIndex"]),
                box=_box(raw["rect"], "GT field rect"),
                field_type=map_type(str(raw.get("type", "text"))), label=label,
                label_required=bool(raw.get("labelRequired", True)),
                label_verification=str(raw.get("labelVerification", "none")),
                verification=str(raw.get("verification", "unverified")),
                group=raw.get("group"),
            ))
        sha = _sha256_of_file(path)
        return FieldGroundTruth(
            document, fields, [], sha, "corpus-gt-1.1.0",
            (data.get("metricsCompatibility") or {}).get("note"), "vector",
            "corpus GT 1.1.0; labelVerification none carries no label")
    return _field_gt_v1(data, path)
