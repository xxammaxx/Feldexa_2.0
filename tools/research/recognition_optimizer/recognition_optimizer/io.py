"""Deterministic IO for production runs and FEX-DE ground truth."""
from __future__ import annotations
import json
from pathlib import Path
from typing import Any

from .schema import (
    Box, GtDocument, GtField, OcrLine, OcrWord, PageInfo, RunDocument, Suggestion, map_type,
)

def _box(raw: dict[str, Any], prefix: str = "") -> Box:
    def get(name: str) -> float:
        return float(raw[f"{prefix}{name}"])
    if "xPt" in raw:
        return Box(get("xPt"), get("yPt"), get("widthPt"), get("heightPt"))
    return Box(float(raw["x"]), float(raw["y"]), float(raw["width"]), float(raw["height"]))

def load_run(path: str | Path) -> RunDocument:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    content = data["content"]
    pages: list[PageInfo] = []
    for page in content.get("pages", []):
        geo = page.get("geometry") or {}
        crop = geo.get("cropBox") or {}
        pages.append(PageInfo(int(page["index"]), float(crop.get("width", 0)), float(crop.get("height", 0))))
    suggestions = []
    for raw in content.get("suggestions", []):
        suggestions.append(Suggestion(
            id=str(raw["id"]), page_index=int(raw["pageIndex"]), box=_box(raw["rect"]),
            field_type=str(raw.get("proposedType", "text")),
            label_text=raw.get("labelText"), confidence=float(raw.get("confidence", 0.0)),
            evidence=dict(raw.get("evidence") or {}),
        ))
    ocr_lines = []
    for raw in (data.get("ocrControl") or {}).get("lines", []) or []:
        words = []
        for w in raw.get("words", []) or []:
            words.append(OcrWord(str(w.get("text", "")), _box(w["rect"]), float(w.get("confidence", 0.0))))
        ocr_lines.append(OcrLine(str(raw.get("text", "")), _box(raw["rect"]), float(raw.get("confidence", 0.0)), words))
    return RunDocument(str(data.get("suiteId", "")), pages, suggestions, ocr_lines)

def load_corpus_gt(path: str | Path) -> GtDocument:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    form = data.get("form", {})
    pages = [PageInfo(int(p["index"]), float(p["widthPt"]), float(p["heightPt"])) for p in data.get("pages", [])]
    fields = []
    for raw in data.get("fields", []):
        fields.append(GtField(
            id=str(raw["id"]), page_index=int(raw["pageIndex"]), box=_box(raw["rect"]),
            field_type=map_type(str(raw.get("type", "text"))), label=raw.get("label"),
            label_required=bool(raw.get("labelRequired", True)),
            label_verification=str(raw.get("labelVerification", "none")),
            verification=str(raw.get("verification", "unverified")), group=raw.get("group"),
        ))
    return GtDocument(
        suite_id=str(form.get("id", data.get("kind", ""))), family=str(form.get("family", "")),
        split=str(form.get("split", "")), source_sha256=str(form.get("sha256", "")), pages=pages, fields=fields,
    )

def to_metrics_gt(doc: GtDocument) -> dict[str, Any]:
    """Convert corpus GT 1.1.0 to tools/metrics field GT v1 (radio->checkbox, choice->text)."""
    return {
        "schemaVersion": 1,
        "suiteId": f"fex-de-corpus-gt-{doc.suite_id}",
        "document": {"family": doc.family, "split": doc.split, "sourceSha256": doc.source_sha256,
                     "note": "converted from FEX-DE corpus GT 1.1.0; no product predictions"},
        "provenance": {"kind": "vector", "note": "AcroForm widgets + vector/text verification"},
        "pages": [{"index": p.index, "width": p.width, "height": p.height} for p in doc.pages],
        "fields": [{
            "id": f.id, "pageIndex": f.page_index,
            "rect": {"x": f.box.x, "y": f.box.y, "width": f.box.width, "height": f.box.height},
            "type": f.field_type, "labelRequired": f.label_required,
            "label": f.label if f.label_verification != "none" else None,
            "verification": {"state": "unverified" if f.verification == "unverified" else "verified", "method": "vector"},
        } for f in doc.fields],
    }

def write_json(path: str | Path, value: Any) -> None:
    Path(path).write_text(json.dumps(value, indent=1, sort_keys=True) + "\n", encoding="utf-8")
