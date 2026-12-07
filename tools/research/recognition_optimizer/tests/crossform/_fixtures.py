"""Synthetic fixtures for cross-form harness tests."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any, Iterable, Sequence


def source_sha(name: str) -> str:
    return hashlib.sha256(name.encode("utf-8")).hexdigest()


def field(field_id: str, x: float, y: float, width: float, height: float,
          field_type: str, label: str | None, *,
          label_required: bool = True) -> dict[str, Any]:
    return {
        "id": field_id,
        "pageIndex": 0,
        "rect": {"xPt": x, "yPt": y, "widthPt": width, "heightPt": height},
        "type": field_type,
        "label": label,
        "labelRequired": label_required,
        "labelVerification": "text-confirmed" if label is not None else "none",
        "verification": "widget-rect+vector-confirmed",
        "group": None,
    }


def suggestion(suggestion_id: str, x: float, y: float, width: float,
               height: float, field_type: str,
               label: str | None) -> dict[str, Any]:
    return {
        "id": suggestion_id,
        "pageIndex": 0,
        "rect": {"x": x, "y": y, "width": width, "height": height},
        "proposedType": field_type,
        "confidence": 0.9,
        "labelText": label,
        "evidence": {},
    }


def write_gt_artifact(root: Path,
                      forms: Sequence[tuple[str, str, str, Sequence[dict[str, Any]]]]
                      ) -> None:
    """forms: (form_id, family, split, fields)."""
    manifest_forms = []
    for form_id, family, split, fields in forms:
        directory = root / split
        directory.mkdir(parents=True, exist_ok=True)
        sha = source_sha(form_id)
        document = {
            "kind": "fex-de-field-ground-truth",
            "schemaVersion": "1.1.0",
            "form": {
                "id": form_id,
                "family": family,
                "split": split,
                "sha256": sha,
                "pageCount": 1,
            },
            "pages": [{"index": 0, "widthPt": 612.0, "heightPt": 792.0}],
            "fields": list(fields),
            "metricsCompatibility": {"note": "synthetic"},
        }
        path = directory / f"{form_id}.json"
        path.write_text(json.dumps(document), encoding="utf-8")
        label_required = sum(1 for item in fields if item["labelRequired"])
        manifest_forms.append({
            "id": form_id,
            "family": family,
            "split": split,
            "path": f"{split}/{form_id}.json",
            "sha256": sha,
            "counts": {
                "paperFieldCount": len(fields),
                "labelRequired": label_required,
            },
        })
    manifest = {
        "kind": "fex-de-gt-artifact-manifest",
        "extractorVersion": "1.2.0",
        "forms": manifest_forms,
    }
    (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def write_predictions(directory: Path, form_id: str, family: str, split: str,
                      suggestions: Sequence[dict[str, Any]]) -> Path:
    forms = directory / "forms"
    forms.mkdir(parents=True, exist_ok=True)
    document = {
        "schemaVersion": 1,
        "kind": "fex-de-corpus-form-prediction",
        "evidenceClass": "EMULATOR",
        "form": {"id": form_id, "family": family, "split": split},
        "source": {"sha256": source_sha(form_id)},
        "content": {
            "pages": [{"index": 0,
                       "geometry": {"cropBox": {"width": 612.0, "height": 792.0}}}],
            "suggestions": list(suggestions),
        },
    }
    path = forms / f"{form_id}.json"
    path.write_text(json.dumps(document), encoding="utf-8")
    return path


def standard_artifact(tmp: Path) -> tuple[Path, Path, Path]:
    """Two-family, three-form artifact used by the unit tests."""
    gt_root = tmp / "gt"
    pred_root = tmp / "pred"
    write_gt_artifact(gt_root, [
        ("form-a", "alpha", "development", [
            field("a1", 10, 10, 100, 12, "text", "Miete"),
            field("a2", 10, 30, 10, 10, "checkbox", "Ja"),
        ]),
        ("form-b", "alpha", "development", [
            field("b1", 10, 10, 100, 12, "text", "Betrag"),
            field("b2", 10, 30, 100, 12, "text", "Datum"),
        ]),
        ("form-c", "beta", "validation", [
            field("c1", 10, 10, 10, 10, "checkbox", "Ja"),
        ]),
    ])
    write_predictions(pred_root, "form-a", "alpha", "development", [
        suggestion("a-p1", 10, 10, 100, 12, "text", "Miete"),
        suggestion("a-p2", 10, 30, 10, 10, "checkbox", "Ja"),
        suggestion("a-p3", 200, 200, 50, 12, "text", "Extra"),
    ])
    write_predictions(pred_root, "form-b", "alpha", "development", [
        suggestion("b-p1", 10, 10, 100, 12, "text", "Miete"),
        suggestion("b-p2", 200, 200, 50, 12, "text", "Extra"),
    ])
    write_predictions(pred_root, "form-c", "beta", "validation", [
        suggestion("c-p1", 10, 10, 10, 10, "text", "Ja"),
    ])
    return gt_root, pred_root, pred_root / "forms"
