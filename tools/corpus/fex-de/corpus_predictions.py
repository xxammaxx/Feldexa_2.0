#!/usr/bin/env python3
"""Validate per-form corpus predictions and write the metrics/scoring seam.

The Android integration test writes one app-private JSON per corpus form. This
host helper is the only place those files become a run artifact:

* every selected form must have exactly one ``<id>.json`` and no extra file;
* the record's form identity, source SHA-256, byte size and page count must
  match the staged manifest;
* every page must carry a terminal ``complete`` analysis state and every
  suggestion must carry the production fields (id, page, rect, type,
  confidence, labelText, evidence);
* the independent OCR control section must be present;
* a missing or malformed record fails the run instead of being skipped.

It then writes two files:

* ``predictions.json`` — the versioned prediction bundle. It carries the
  per-form records verbatim (production ``content.toJson()`` plus the OCR
  control lines) and explicit ``scoring: false`` / ``groundTruth: null``; it is
  never scored against itself. FEX-DE-METRICS consumes the retained per-form
  records ``evidence/forms/<id>.json`` as ``field_metrics.dart --run``; the
  bundle itself is a container, not a metrics run file.
* ``summary.json`` — a small non-scoring inventory: fields per page, type
  counts, counts of labeled/OCR-backed suggestions, timing and memory.

Usage:
    python3 tools/corpus/fex-de/corpus_predictions.py \
        --staged-manifest /tmp/fex-corpus-staged.json \
        --forms-dir /tmp/fex-corpus-forms \
        --predictions out/predictions.json \
        --summary out/summary.json

Exit codes:
    0  all records validated and written
    1  a missing, extra or invalid record
    2  usage error
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Sequence

PREDICTION_SCHEMA_VERSION = 1
SUMMARY_SCHEMA_VERSION = 1
EVIDENCE_CLASS = "EMULATOR"
_FORM_KEYS = (
    "id",
    "family",
    "split",
    "sha256",
    "sizeBytes",
    "pageCount",
    "sourcePath",
)
_SUGGESTION_KEYS = (
    "id",
    "pageIndex",
    "rect",
    "proposedType",
    "confidence",
    "labelText",
    "evidence",
)


class PredictionError(Exception):
    """A per-form prediction record violates the harness contract."""


def _load_json(path: Path) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise PredictionError(f"file not found: {path}") from exc
    except json.JSONDecodeError as exc:
        raise PredictionError(f"invalid JSON in {path}: {exc}") from exc


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with Path(path).open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _require(mapping: dict[str, Any], key: str, where: str) -> Any:
    if key not in mapping:
        raise PredictionError(f"{where} misses required key {key!r}")
    return mapping[key]


def load_staged_forms(path: Path) -> list[dict[str, Any]]:
    """Read and structurally validate the staged manifest forms."""
    manifest = _load_json(path)
    if not isinstance(manifest, dict):
        raise PredictionError("staged manifest root must be an object")
    if manifest.get("schemaVersion") != 1:
        raise PredictionError("staged manifest has an unsupported schemaVersion")
    forms = manifest.get("forms")
    if not isinstance(forms, list) or not forms:
        raise PredictionError("staged manifest carries no forms")
    checked: list[dict[str, Any]] = []
    ids: set[str] = set()
    for index, form in enumerate(forms):
        if not isinstance(form, dict):
            raise PredictionError(f"staged manifest form {index} is not an object")
        for key in _FORM_KEYS:
            if key not in form:
                raise PredictionError(
                    f"staged manifest form {index} misses {key!r}"
                )
        form_id = form["id"]
        if not isinstance(form_id, str) or not form_id:
            raise PredictionError("staged manifest form has an invalid id")
        if form_id in ids:
            raise PredictionError(f"duplicate staged form id {form_id}")
        ids.add(form_id)
        for key in ("sizeBytes", "pageCount"):
            value = form[key]
            if not isinstance(value, int) or isinstance(value, bool) or value <= 0:
                raise PredictionError(
                    f"staged manifest form {form_id} has an invalid {key}"
                )
        if not isinstance(form["sha256"], str):
            raise PredictionError(
                f"staged manifest form {form_id} has an invalid sha256"
            )
        checked.append(form)
    return checked


def _check_rect(rect: Any, where: str) -> None:
    if not isinstance(rect, dict):
        raise PredictionError(f"{where} rect is not an object")
    for key in ("x", "y", "width", "height"):
        value = rect.get(key)
        if not isinstance(value, (int, float)) or isinstance(value, bool):
            raise PredictionError(f"{where} rect.{key} is not numeric")
        if key in ("width", "height") and value <= 0:
            raise PredictionError(f"{where} rect.{key} is not positive")


def validate_record(
    record: Any, form: dict[str, Any], *, page_count: int
) -> dict[str, Any]:
    """Validate one per-form record against its staged form entry."""
    form_id = form["id"]
    where = f"prediction {form_id}"
    if not isinstance(record, dict):
        raise PredictionError(f"{where} is not a JSON object")
    if record.get("schemaVersion") != PREDICTION_SCHEMA_VERSION:
        raise PredictionError(f"{where} has an unsupported schemaVersion")
    if record.get("kind") != "fex-de-corpus-form-prediction":
        raise PredictionError(f"{where} has an unexpected kind")
    if record.get("evidenceClass") != EVIDENCE_CLASS:
        raise PredictionError(
            f"{where} evidenceClass is not {EVIDENCE_CLASS}"
        )
    recorded_form = _require(record, "form", where)
    if not isinstance(recorded_form, dict):
        raise PredictionError(f"{where} form is not an object")
    for key in ("id", "family", "split"):
        if recorded_form.get(key) != form[key]:
            raise PredictionError(
                f"{where} form.{key} does not match the staged manifest"
            )
    source = _require(record, "source", where)
    if not isinstance(source, dict):
        raise PredictionError(f"{where} source is not an object")
    if source.get("sha256") != form["sha256"]:
        raise PredictionError(f"{where} source sha256 does not match")
    if source.get("sizeBytes") != form["sizeBytes"]:
        raise PredictionError(f"{where} source sizeBytes does not match")
    if source.get("pageCount") != page_count:
        raise PredictionError(f"{where} source pageCount does not match")
    content = _require(record, "content", where)
    if not isinstance(content, dict):
        raise PredictionError(f"{where} content is not an object")
    # RevisionContent.toJson() has no pageCount key; the page list is the
    # production source of truth and must match the manifest page count.
    pages = content.get("pages")
    if not isinstance(pages, list) or len(pages) != page_count:
        raise PredictionError(f"{where} content.pages length does not match")
    for index, page in enumerate(pages):
        if not isinstance(page, dict):
            raise PredictionError(f"{where} page {index} is not an object")
        if page.get("index") != index:
            raise PredictionError(f"{where} page {index} has a wrong index")
        if page.get("analysis") != "complete":
            raise PredictionError(
                f"{where} page {index} analysis is {page.get('analysis')!r}"
            )
        if page.get("failure") is not None:
            raise PredictionError(f"{where} page {index} carries a failure")
    suggestions = content.get("suggestions")
    if not isinstance(suggestions, list):
        raise PredictionError(f"{where} content.suggestions is not a list")
    for suggestion in suggestions:
        if not isinstance(suggestion, dict):
            raise PredictionError(f"{where} suggestion is not an object")
        for key in _SUGGESTION_KEYS:
            if key not in suggestion:
                raise PredictionError(f"{where} suggestion misses {key!r}")
        page_index = suggestion["pageIndex"]
        if not isinstance(page_index, int) or not 0 <= page_index < page_count:
            raise PredictionError(f"{where} suggestion pageIndex is invalid")
        _check_rect(suggestion["rect"], where)
        if not isinstance(suggestion["proposedType"], str):
            raise PredictionError(f"{where} suggestion proposedType is invalid")
        confidence = suggestion["confidence"]
        if not isinstance(confidence, (int, float)) or isinstance(confidence, bool):
            raise PredictionError(f"{where} suggestion confidence is invalid")
        label = suggestion["labelText"]
        if label is not None and not isinstance(label, str):
            raise PredictionError(f"{where} suggestion labelText is invalid")
        evidence = suggestion["evidence"]
        if not isinstance(evidence, dict) or not isinstance(
            evidence.get("ocrUsed"), bool
        ):
            raise PredictionError(f"{where} suggestion evidence is invalid")
    ocr_control = _require(record, "ocrControl", where)
    if not isinstance(ocr_control, dict):
        raise PredictionError(f"{where} ocrControl is not an object")
    if ocr_control.get("pageIndex") != 0:
        raise PredictionError(f"{where} ocrControl pageIndex is not 0")
    lines = ocr_control.get("lines")
    if not isinstance(lines, list):
        raise PredictionError(f"{where} ocrControl.lines is not a list")
    for line in lines:
        if not isinstance(line, dict):
            raise PredictionError(f"{where} ocrControl line is not an object")
        if not isinstance(line.get("text"), str):
            raise PredictionError(f"{where} ocrControl line text is invalid")
        _check_rect(line.get("rect"), where)
    timing = _require(record, "timing", where)
    if not isinstance(timing, dict):
        raise PredictionError(f"{where} timing is not an object")
    memory = _require(record, "memory", where)
    if not isinstance(memory, dict):
        raise PredictionError(f"{where} memory is not an object")
    return record


def _type_counts(suggestions: Sequence[dict[str, Any]]) -> dict[str, int]:
    counts = Counter(
        suggestion["proposedType"]
        for suggestion in suggestions
        if isinstance(suggestion.get("proposedType"), str)
    )
    return dict(sorted(counts.items()))


def _labeled(suggestion: dict[str, Any]) -> bool:
    label = suggestion.get("labelText")
    return isinstance(label, str) and bool(label.strip())


def _ocr_used(suggestion: dict[str, Any]) -> bool:
    evidence = suggestion.get("evidence")
    return isinstance(evidence, dict) and evidence.get("ocrUsed") is True


def summarise_form(record: dict[str, Any]) -> dict[str, Any]:
    """Build one non-scoring summary entry from a validated record."""
    content = record["content"]
    pages = content["pages"]
    suggestions = content["suggestions"]
    page_counts: Counter[int] = Counter()
    for suggestion in suggestions:
        page_counts[suggestion["pageIndex"]] += 1
    timing = record["timing"]
    return {
        "id": record["form"]["id"],
        "family": record["form"]["family"],
        "split": record["form"]["split"],
        "pageCount": len(pages),
        "suggestionCount": len(suggestions),
        "labeledCount": sum(1 for item in suggestions if _labeled(item)),
        "ocrUsedCount": sum(1 for item in suggestions if _ocr_used(item)),
        "typeCounts": _type_counts(suggestions),
        "pages": [
            {
                "index": page["index"],
                "analysis": page["analysis"],
                "suggestionCount": page_counts.get(page["index"], 0),
            }
            for page in pages
        ],
        "timing": timing,
        "memory": record["memory"],
        "ocrControl": {
            "pageIndex": record["ocrControl"]["pageIndex"],
            "lineCount": len(record["ocrControl"]["lines"]),
        },
    }


def _numeric(value: Any) -> int | float | None:
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value
    return None


def build_summary(
    records: Sequence[dict[str, Any]], *, corpus_version: str
) -> dict[str, Any]:
    forms = [summarise_form(record) for record in records]
    timing_keys = ("importMs", "analysisMs", "productionAnalysisMs", "ocrControlMs", "totalMs")
    timing_totals: dict[str, int | float] = {}
    for key in timing_keys:
        values = [
            value
            for form in forms
            for value in (_numeric(form["timing"].get(key)),)
            if value is not None
        ]
        timing_totals[key] = sum(values)
    return {
        "schemaVersion": SUMMARY_SCHEMA_VERSION,
        "kind": "fex-de-corpus-summary",
        "task": "FEX-DE-CROSSFORM-HARNESS",
        "corpusVersion": corpus_version,
        "evidenceClass": EVIDENCE_CLASS,
        "scoring": False,
        "groundTruth": None,
        "forms": forms,
        "totals": {
            "forms": len(forms),
            "pages": sum(form["pageCount"] for form in forms),
            "suggestions": sum(form["suggestionCount"] for form in forms),
            "labeled": sum(form["labeledCount"] for form in forms),
            "ocrUsed": sum(form["ocrUsedCount"] for form in forms),
            "ocrControlLines": sum(
                form["ocrControl"]["lineCount"] for form in forms
            ),
            "timingMs": timing_totals,
        },
    }


def _write_json_atomic(path: Path, payload: Any) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(
        json.dumps(payload, indent=1, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    os.replace(temporary, path)


def merge(
    staged_manifest: Path,
    forms_dir: Path,
    *,
    predictions_path: Path,
    summary_path: Path,
    device: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Validate every record, then write the predictions and summary seam."""
    forms = load_staged_forms(staged_manifest)
    manifest = _load_json(staged_manifest)
    corpus_version = manifest.get("corpusVersion")
    if not isinstance(corpus_version, str) or not corpus_version:
        raise PredictionError("staged manifest carries no corpusVersion")
    expected = {f"{form['id']}.json" for form in forms}
    if not Path(forms_dir).is_dir():
        raise PredictionError(f"form directory not found: {forms_dir}")
    actual = {
        entry.name
        for entry in Path(forms_dir).iterdir()
        if entry.is_file()
    }
    missing = sorted(expected - actual)
    extra = sorted(actual - expected)
    if missing or extra:
        raise PredictionError(
            f"form directory mismatch: missing={missing} extra={extra}"
        )
    records: list[dict[str, Any]] = []
    for form in forms:
        record_path = Path(forms_dir) / f"{form['id']}.json"
        record = validate_record(
            _load_json(record_path), form, page_count=form["pageCount"]
        )
        records.append(record)
    predictions = {
        "schemaVersion": PREDICTION_SCHEMA_VERSION,
        "kind": "fex-de-corpus-predictions",
        "task": "FEX-DE-CROSSFORM-HARNESS",
        "corpusVersion": corpus_version,
        "evidenceClass": EVIDENCE_CLASS,
        "scoring": False,
        "groundTruth": None,
        "device": device or {},
        "forms": records,
    }
    summary = build_summary(records, corpus_version=corpus_version)
    _write_json_atomic(predictions_path, predictions)
    _write_json_atomic(summary_path, summary)
    return summary


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Validate per-form corpus prediction records and write the "
            "predictions/summary seam."
        )
    )
    parser.add_argument("--staged-manifest", type=Path, required=True)
    parser.add_argument("--forms-dir", type=Path, required=True)
    parser.add_argument("--predictions", type=Path, required=True)
    parser.add_argument("--summary", type=Path, required=True)
    parser.add_argument("--device-json", type=Path, default=None)
    args = parser.parse_args(argv)
    device: dict[str, Any] | None = None
    if args.device_json is not None:
        loaded = _load_json(args.device_json)
        if not isinstance(loaded, dict):
            print(
                "corpus_predictions: --device-json must be an object",
                file=sys.stderr,
            )
            return 2
        device = loaded
    try:
        summary = merge(
            args.staged_manifest,
            args.forms_dir,
            predictions_path=args.predictions,
            summary_path=args.summary,
            device=device,
        )
    except PredictionError as exc:
        print(f"corpus_predictions: {exc}", file=sys.stderr)
        return 1
    totals = summary["totals"]
    print(
        f"predictions_ok forms={totals['forms']} pages={totals['pages']} "
        f"suggestions={totals['suggestions']} labeled={totals['labeled']} "
        f"ocrUsed={totals['ocrUsed']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
