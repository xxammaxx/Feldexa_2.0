"""CLI: evaluate mask/line-clean information loss on prepared artifacts.

Preparation is explicit and auditable (see ``info_loss.prepare``)::

    python -m info_loss.prepare --pdf <pdf> --artifacts artifacts/wohngeld --dpi 200 --dpi 300

The evaluation reads only prepared files, the PDF text layer, the independent
GT label spans and the frozen detector inventory. No GT rectangle, label text
or product prediction is drawn into any raster or shown to OCR.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import subprocess
from pathlib import Path
from typing import Any, Sequence

import numpy as np
from PIL import Image

from .evaluate import (
    destroyed_text_tokens,
    evaluate_variant_page,
    label_spans_inside_fields,
    summarise_variants,
    _join_tokens,
    _tokens_in_spans,
)
from .inventory import inventory
from .model import Rect
from .ocr import OcrEngine, parse_tesseract_tsv, tesseract_version
from .pdf_primitives import (
    attach_widgets,
    load_document,
    parse_pdf_evidence,
    parse_pdftotext_bbox,
    parse_qpdf_widgets,
)
from .textnorm import character_recall, fold_text

VARIANTS = ("orig", "mask", "clean")


def _read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def _read_gray(path: Path) -> np.ndarray:
    return np.array(Image.open(path).convert("L"), dtype=np.uint8)


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 16), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _dpi_dir(artifacts: Path, dpi: float) -> Path:
    return artifacts / f"{dpi:g}"


def _pixel_rect(rect: Rect, dpi: float, shape: tuple[int, int]) -> tuple[int, int, int, int]:
    x0 = max(0, int(np.floor(rect.x * dpi / 72.0)))
    y0 = max(0, int(np.floor(rect.y * dpi / 72.0)))
    x1 = min(shape[1], int(np.ceil(rect.right * dpi / 72.0)))
    y1 = min(shape[0], int(np.ceil(rect.bottom * dpi / 72.0)))
    return x0, y0, x1, y1


def _ink_retention(before: np.ndarray, after: np.ndarray, rect: Rect, dpi: float) -> float | None:
    x0, y0, x1, y1 = _pixel_rect(rect, dpi, before.shape)
    if x1 <= x0 or y1 <= y0:
        return None
    ink = before[y0:y1, x0:x1] < 128
    total = int(ink.sum())
    if total < 5:
        return None
    return float((ink & (after[y0:y1, x0:x1] < 128)).sum()) / total


def _tsv_stats(path: Path) -> dict[str, int]:
    """Validate that a TSV carries word rows, not only the header."""
    text = path.read_text(encoding="utf-8")
    rows = list(csv.DictReader(io.StringIO(text), delimiter="\t"))
    words = [
        row for row in rows
        if row.get("level") == "5" and (row.get("text") or "").strip()
    ]
    return {"bytes": len(text.encode("utf-8")), "rows": len(rows), "words": len(words)}


def _reference_page(document_page, pdftotext_page):
    if document_page.tokens or not pdftotext_page.tokens:
        return document_page
    return type(document_page)(
        page_index=document_page.page_index,
        width_pt=document_page.width_pt,
        height_pt=document_page.height_pt,
        rotation=document_page.rotation,
        source_kind=document_page.source_kind,
        text_lines=document_page.text_lines,
        tokens=pdftotext_page.tokens,
        vector_paths=document_page.vector_paths,
        widgets=document_page.widgets,
    )


def evaluate_dpi(
    document,
    reference_pages,
    gt: dict[str, Any],
    artifacts: Path,
    dpi: float,
    engine: OcrEngine,
) -> dict[str, Any]:
    root = _dpi_dir(artifacts, dpi)
    gt_fields = gt.get("fields", [])
    page_results: dict[str, list[dict[str, Any]]] = {variant: [] for variant in VARIANTS}
    destroyed: dict[str, list[dict[str, Any]]] = {variant: [] for variant in VARIANTS}
    token_ink: dict[str, list[float]] = {variant: [] for variant in VARIANTS}
    ocr_integrity: dict[str, dict[str, int]] = {variant: {"files": 0, "rows": 0, "words": 0} for variant in VARIANTS}
    inside_rows: list[dict[str, Any]] = []
    page_meta: list[dict[str, Any]] = []
    originals: dict[int, np.ndarray] = {}

    for page_index in range(document.page_count):
        reference = _reference_page(document.pages[page_index], reference_pages[page_index])
        detector = _read_json(root / f"fields-p{page_index + 1}.json")
        detector_fields = detector.get("fields", [])
        original = _read_gray(root / "render" / f"page-{page_index + 1}.png")
        mask = _read_gray(root / f"mask-p{page_index + 1}.pgm")
        clean = _read_gray(root / f"lineclean-p{page_index + 1}.png")
        if not (original.shape == mask.shape == clean.shape):
            raise ValueError(f"page {page_index + 1}: raster shapes differ")
        originals[page_index] = original
        page_gt_fields = [field for field in gt_fields if field.get("pageIndex") == page_index]
        inside = label_spans_inside_fields(page_gt_fields, detector_fields)
        page_meta.append(
            {
                "pageIndex": page_index,
                "rasterSizePx": [int(original.shape[1]), int(original.shape[0])],
                "detectorFields": len(detector_fields),
                "detectorMaskPixels": detector.get("maskedPixelCount"),
                "detectorMaskedFields": detector.get("maskedFieldCount"),
                "gtFields": len(page_gt_fields),
                "gtLabeledFields": sum(1 for field in page_gt_fields if field.get("label")),
            }
        )
        candidate_pages = {}
        for variant in VARIANTS:
            after = {"orig": original, "mask": mask, "clean": clean}[variant]
            for token in reference.tokens:
                retention = _ink_retention(original, after, token.rect, dpi)
                if retention is not None:
                    token_ink[variant].append(retention)
            tsv_path = root / f"ocr-p{page_index + 1}-{variant}.tsv"
            stats = _tsv_stats(tsv_path)
            if stats["words"] == 0:
                raise ValueError(f"{tsv_path} has no OCR word rows")
            ocr_integrity[variant]["files"] += 1
            ocr_integrity[variant]["rows"] += stats["rows"]
            ocr_integrity[variant]["words"] += stats["words"]
            candidate = parse_tesseract_tsv(
                tsv_path.read_text(encoding="utf-8"),
                page_index,
                reference.width_pt,
                reference.height_pt,
                dpi,
            )
            candidate_pages[variant] = candidate
            page_results[variant].append(
                evaluate_variant_page(reference, candidate, page_gt_fields, detector_fields)
            )
            after = {"orig": original, "mask": mask, "clean": clean}[variant]
            destroyed[variant].extend(
                destroyed_text_tokens(
                    reference, original, after, dpi, detector_fields=detector_fields
                )
            )
        for row in inside:
            row["pageIndex"] = page_index
            span = Rect(
                row["spanRect"]["x"], row["spanRect"]["y"],
                row["spanRect"]["width"], row["spanRect"]["height"],
            )
            row.setdefault("inkRetention", {})[ "orig"] = _ink_retention(
                original, original, span, dpi
            )
            row["inkRetention"]["mask"] = _ink_retention(original, mask, span, dpi)
            row["inkRetention"]["clean"] = _ink_retention(original, clean, span, dpi)
            reference_text = fold_text(row["spanText"])
            for variant in VARIANTS:
                tokens = _tokens_in_spans(candidate_pages[variant].tokens, [(row["spanText"], span)])
                hypothesis = fold_text(_join_tokens(tokens))
                row.setdefault("ocr", {})[variant] = {
                    "text": _join_tokens(tokens),
                    "charRecall": round(character_recall(reference_text, hypothesis), 4),
                }
            inside_rows.append(row)

    # Missing labels: labelled GT fields whose label was not recovered.
    missing: list[dict[str, Any]] = []
    for variant in VARIANTS:
        for page in page_results[variant]:
            for label in page["labels"]:
                if label["recovered"]:
                    continue
                missing.append(
                    {
                        "dpi": dpi,
                        "variant": variant,
                        "pageIndex": page["pageIndex"],
                        "fieldId": label["fieldId"],
                        "label": label["label"],
                        "charRecall": label["charRecall"],
                        "positioned": label["positioned"],
                        "insideDetectedField": label["insideDetectedField"],
                    }
                )

    summary = summarise_variants(page_results)
    for variant, rows in summary.items():
        destroyed_count = len(destroyed[variant])
        rows["destroyedTextTokens"] = destroyed_count
        rows["destroyedReferenceWords"] = sum(
            1
            for row in destroyed[variant]
            for _ in row["text"].split()
        )
        retentions = token_ink[variant]
        rows["tokenInkRetention"] = {
            "tokensMeasured": len(retentions),
            "meanRetention": round(float(np.mean(retentions)), 4) if retentions else None,
            "minRetention": round(float(np.min(retentions)), 4) if retentions else None,
            "tokensBelow10Pct": sum(1 for value in retentions if value <= 0.10),
            "tokensBelow50Pct": sum(1 for value in retentions if value <= 0.50),
        }
    return {
        "dpi": dpi,
        "pageMeta": page_meta,
        "ocrIntegrity": ocr_integrity,
        "summary": summary,
        "pageResults": page_results,
        "destroyedTextTokens": destroyed,
        "labelsInsideDetectedFields": inside_rows,
        "missingLabels": missing,
    }


def run(
    pdf: Path,
    gt_path: Path,
    artifacts: Path,
    *,
    dpis: Sequence[float],
    engine: OcrEngine | None = None,
) -> dict[str, Any]:
    gt = _read_json(gt_path)
    document = load_document(
        pdf,
        document_id=gt.get("form", {}).get("id", pdf.stem),
        source_sha256=_sha256(pdf),
    )
    qpdf_text = subprocess.run(
        ["qpdf", "--json", str(pdf)], capture_output=True, text=True, check=True
    ).stdout
    widgets = parse_qpdf_widgets(qpdf_text)
    document = attach_widgets(document, widgets)
    evidence = parse_pdf_evidence(pdf, qpdf_json_text=qpdf_text)
    reference_pages = parse_pdftotext_bbox(
        (artifacts / "pdf" / "text-layer.html").read_text(encoding="utf-8")
    )
    ocr_engine = engine or tesseract_version()
    runs = {
        f"{dpi:g}": evaluate_dpi(document, reference_pages, gt, artifacts, dpi, ocr_engine)
        for dpi in dpis
    }
    return {
        "schemaVersion": 2,
        "task": "FEX-DE-10A",
        "mode": "controlled-information-loss",
        "fixture": {
            "pdf": str(pdf),
            "sha256": _sha256(pdf),
            "pageCount": document.page_count,
            "formId": gt.get("form", {}).get("id"),
            "gt": str(gt_path),
            "gtSha256": _sha256(gt_path),
            "gtLabeledFields": sum(1 for field in gt.get("fields", []) if field.get("label")),
            "gtFields": len(gt.get("fields", [])),
        },
        "raster": {"dpis": list(dpis), "variants": list(VARIANTS)},
        "ocr": {
            "engine": ocr_engine.name,
            "version": ocr_engine.version,
            "languages": list(ocr_engine.languages),
            "oem": ocr_engine.oem,
            "psm": ocr_engine.psm,
            "diagnosticOnly": True,
            "missingGermanModel": "deu" not in ocr_engine.languages,
            "settings": "single-threaded Tesseract, fixed psm/oem, --dpi per run",
        },
        "primitives": inventory(document),
        "pdfEvidence": evidence,
        "runs": runs,
    }


def _fmt(value: Any, digits: int = 3) -> str:
    if value is None:
        return "-"
    if isinstance(value, float):
        return f"{value:.{digits}f}"
    return str(value)


def write_markdown(payload: dict[str, Any], path: Path) -> None:
    lines = [
        "# FEX-DE-10A controlled information-loss metrics",
        "",
        f"- Fixture: `{payload['fixture']['formId']}` ({payload['fixture']['pageCount']} pages)",
        f"- PDF sha256: `{payload['fixture']['sha256']}`",
        f"- OCR: {payload['ocr']['engine']} {payload['ocr']['version']} "
        f"({'+'.join(payload['ocr']['languages'])}, OEM {payload['ocr']['oem']}, PSM {payload['ocr']['psm']})",
        "- Reference: independent PDF text layer (Poppler word boxes, MuPDF chars).",
        "",
    ]
    for dpi_key, run in payload["runs"].items():
        lines += [
            f"## {dpi_key} DPI",
            "",
            "| Page | Ref words | Exact recall orig/mask/clean | Fuzzy recall orig/mask/clean | CER orig/mask/clean | Labels recovered orig/mask/clean |",
            "|---:|---:|---|---|---|---|",
        ]
        pages = run["pageResults"]
        for index in range(len(pages["orig"])):
            orig, mask, clean = (pages[v][index] for v in VARIANTS)
            lines.append(
                f"| {index + 1} | {orig['referenceWords']} | "
                f"{_fmt(orig['exactWordRecall'])}/{_fmt(mask['exactWordRecall'])}/{_fmt(clean['exactWordRecall'])} | "
                f"{_fmt(orig['fuzzyWordRecall'])}/{_fmt(mask['fuzzyWordRecall'])}/{_fmt(clean['fuzzyWordRecall'])} | "
                f"{_fmt(orig['cer'], 4)}/{_fmt(mask['cer'], 4)}/{_fmt(clean['cer'], 4)} | "
                f"{orig['labelsRecovered']}/{mask['labelsRecovered']}/{clean['labelsRecovered']} "
                f"(of {orig['labelCount']}) |"
            )
        lines += [
            "",
            "| Variant | Exact recall | Fuzzy recall | CER | Label coverage | Label recovery | Destroyed text tokens |",
            "|---|---:|---:|---:|---:|---:|---:|",
        ]
        for variant in VARIANTS:
            row = run["summary"][variant]
            lines.append(
                f"| {variant} | {_fmt(row['exactWordRecall'], 4)} | {_fmt(row['fuzzyWordRecall'], 4)} | "
                f"{_fmt(row.get('cer'), 4)} | {_fmt(row['labelCoverage'])} | {_fmt(row['labelRecovery'])} | "
                f"{row['destroyedTextTokens']} |"
            )
        lines.append("")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", required=True, type=Path)
    parser.add_argument("--gt", required=True, type=Path)
    parser.add_argument("--artifacts", required=True, type=Path)
    parser.add_argument("--dpi", action="append", type=float, required=True)
    parser.add_argument("--out-json", required=True, type=Path)
    parser.add_argument("--out-md", required=True, type=Path)
    args = parser.parse_args(argv)
    payload = run(
        args.pdf, args.gt, args.artifacts, dpis=tuple(args.dpi)
    )
    args.out_json.parent.mkdir(parents=True, exist_ok=True)
    args.out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    write_markdown(payload, args.out_md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
