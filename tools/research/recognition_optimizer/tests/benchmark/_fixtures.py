"""Small builders for synthetic benchmark inputs (no corpus data)."""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Sequence

SHA_DEV = "1" * 64
SHA_DEV_B = "2" * 64
SHA_VAL = "3" * 64
SHA_HOLD = "4" * 64


def rect(x: float, y: float, width: float, height: float) -> dict[str, float]:
    return {"x": x, "y": y, "width": width, "height": height}


def field(field_id: str, page: int, box: dict[str, float], field_type: str = "text",
          label: str | None = None, label_required: bool = True,
          verification: str = "verified", row_group: str | None = None) -> dict[str, Any]:
    raw = {
        "id": field_id, "pageIndex": page, "rect": box, "type": field_type,
        "labelRequired": label_required, "label": label,
        "verification": {"state": verification, "method": "synthetic"},
    }
    if row_group is not None:
        raw["rowGroup"] = row_group
    return raw


def write_field_gt(path: str | Path, *, suite_id: str, family: str, split: str,
                   source_sha: str, fields: Sequence[dict[str, Any]],
                   text_lines: Sequence[dict[str, Any]] = (),
                   pages: Sequence[dict[str, Any]] = ()) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if not pages:
        page_indexes = sorted({item["pageIndex"] for item in fields}) or [0]
        pages = [{"index": index, "width": 600.0, "height": 800.0}
                 for index in page_indexes]
    payload = {
        "schemaVersion": 1, "suiteId": suite_id,
        "document": {"family": family, "split": split, "sourceSha256": source_sha},
        "provenance": {"kind": "synthetic", "note": "unit fixture"},
        "pages": list(pages), "fields": list(fields),
        "textLines": list(text_lines),
    }
    path.write_text(json.dumps(payload, indent=1), encoding="utf-8")
    return path


def suggestion(suggestion_id: str, page: int, box: dict[str, float],
               field_type: str = "text", label: str | None = None) -> dict[str, Any]:
    return {
        "id": suggestion_id, "pageIndex": page, "rect": box,
        "proposedType": field_type, "labelText": label,
        "confidence": 0.9, "evidence": {},
    }


def write_run(path: str | Path, *, form_id: str, family: str, split: str,
              source_sha: str, suggestions: Sequence[dict[str, Any]],
              ocr_lines: Sequence[dict[str, Any]] = (),
              ocr_page_index: int = 0, evidence_class: str = "EMULATOR",
              timing: dict[str, Any] | None = None,
              memory: dict[str, Any] | None = None) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    page_indexes = sorted({item["pageIndex"] for item in suggestions} or {0})
    payload: dict[str, Any] = {
        "schemaVersion": 1, "kind": "fex-de-corpus-form-prediction",
        "evidenceClass": evidence_class,
        "form": {"id": form_id, "family": family, "split": split},
        "source": {"sha256": source_sha},
        "content": {
            "pages": [{"index": index, "geometry": {"cropBox": {"width": 600.0,
                                                                "height": 800.0}}}
                      for index in page_indexes],
            "suggestions": list(suggestions),
        },
    }
    if ocr_lines:
        payload["ocrControl"] = {"pageIndex": ocr_page_index,
                                 "lines": list(ocr_lines)}
    if timing is not None:
        payload["timing"] = timing
    if memory is not None:
        payload["memory"] = memory
    path.write_text(json.dumps(payload, indent=1), encoding="utf-8")
    return path


def write_t403_run(path: str | Path, *, suite_id: str, fixture_sha: str,
                   suggestions: Sequence[dict[str, Any]]) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    indexes = sorted({item["pageIndex"] for item in suggestions} or {0})
    payload = {
        "schemaVersion": 1, "suiteId": suite_id, "fixtureSha256": fixture_sha,
        "evidenceClass": "EMULATOR",
        "content": {
            "pages": [{"index": index, "geometry": {"cropBox": {"width": 600.0,
                                                                "height": 800.0}}}
                      for index in indexes],
            "suggestions": list(suggestions),
        },
    }
    path.write_text(json.dumps(payload, indent=1), encoding="utf-8")
    return path


def write_manifest(path: str | Path, forms: Sequence[dict[str, Any]]) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": "1.1.0", "kind": "fex-de-gt-artifact-manifest",
        "coordinateSpace": "page-display-points-top-left",
        "forms": list(forms),
    }
    path.write_text(json.dumps(payload, indent=1), encoding="utf-8")
    return path


def write_run_index(path: str | Path, runs: dict[str, Any]) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"schemaVersion": 1, "runs": runs}, indent=1),
                    encoding="utf-8")
    return path


def write_assignments(path: str | Path, *, form_id: str, source_sha: str,
                      assignments: Sequence[dict[str, Any]],
                      engine: tuple[str, str] = ("unit-assignment", "1.0")) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": 1, "kind": "rec-opt-assignment-output",
        "engine": {"name": engine[0], "version": engine[1]},
        "formId": form_id, "sourceSha256": source_sha,
        "assignments": list(assignments),
    }
    path.write_text(json.dumps(payload, indent=1), encoding="utf-8")
    return path


def assignment(field_id: str, label: str | None, status: str = "assigned",
               observation_id: str | None = None, score: float = 1.0,
               evidence: dict[str, Any] | None = None) -> dict[str, Any]:
    return {
        "observationId": observation_id, "fieldId": field_id, "labelText": label,
        "status": status, "score": score, "evidence": evidence or {},
    }


def write_preprocess(path: str | Path, *, form_id: str, source_sha: str,
                     pages: Sequence[dict[str, Any]],
                     evidence_class: str = "PROXY") -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schemaVersion": 1, "kind": "rec-opt-preprocess-report",
        "evidenceClass": evidence_class, "formId": form_id,
        "sourceSha256": source_sha, "pages": list(pages),
    }
    path.write_text(json.dumps(payload, indent=1), encoding="utf-8")
    return path


def proxy_page(page_index: int, identity: float, enhanced: float,
               selected: bool = True) -> dict[str, Any]:
    return {
        "pageIndex": page_index,
        "transforms": [
            {"id": "identity", "metrics": {"lineF1": identity, "boxIoU": 0.8},
             "selected": False},
            {"id": "flatten", "metrics": {"lineF1": enhanced, "boxIoU": 0.9},
             "selected": selected},
        ],
    }
