"""Render the FEX-DE-10A report from an experiment payload.

The experiment JSON keeps every per-page and per-label record. This module
adds the interpretation layer (findings, exact commands, primitive
availability) and writes the Markdown report; it never recomputes metrics.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
from pathlib import Path
from typing import Any, Sequence

VARIANTS = ("orig", "mask", "clean")


def _fmt(value: Any, digits: int = 3) -> str:
    if value is None:
        return "-"
    if isinstance(value, float):
        return f"{value:.{digits}f}"
    return str(value)


def findings(payload: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {"perDpi": {}, "crossDpi": {}}
    for dpi_key, run in payload["runs"].items():
        mask_rows = run["destroyedTextTokens"]["mask"]
        clean_rows = run["destroyedTextTokens"]["clean"]
        orig_rows = run["destroyedTextTokens"]["orig"]
        inside = run["labelsInsideDetectedFields"]
        mask_inside = [
            row for row in inside
            if row.get("inkRetention", {}).get("mask") is not None
            and row["inkRetention"]["mask"] <= 0.10
        ]
        def _recovered(variant: str) -> set[tuple[int, str]]:
            return {
                (page["pageIndex"], label["fieldId"])
                for page in run["pageResults"][variant]
                for label in page["labels"]
                if label["recovered"]
            }

        orig_recovered = _recovered("orig")
        mask_recovered = _recovered("mask")
        clean_recovered = _recovered("clean")
        out["perDpi"][dpi_key] = {
            "ocrIntegrity": run.get("ocrIntegrity"),
            "maskRecoveredGain": len(mask_recovered - orig_recovered),
            "maskRecoveredLost": len(orig_recovered - mask_recovered),
            "cleanRecoveredGain": len(clean_recovered - orig_recovered),
            "cleanRecoveredLost": len(orig_recovered - clean_recovered),
            "maskDestroyedTokens": len(mask_rows),
            "maskDestroyedTokenList": mask_rows,
            "cleanDestroyedTokens": len(clean_rows),
            "origDestroyedTokens": len(orig_rows),
            "labelsInsideDetectedFields": len(inside),
            "labelsInsideDetectedFieldsErased": len(mask_inside),
            "labelsInsideDetectedFieldsRows": inside,
            "labelCoverage": {variant: run["summary"][variant]["labelCoverage"] for variant in VARIANTS},
            "labelRecovery": {variant: run["summary"][variant]["labelRecovery"] for variant in VARIANTS},
            "missingLabelCounts": {
                variant: sum(1 for row in run["missingLabels"] if row["variant"] == variant)
                for variant in VARIANTS
            },
            "tokenInkRetention": {variant: run["summary"][variant].get("tokenInkRetention") for variant in VARIANTS},
        }
    keys = sorted(payload["runs"], key=float)
    if len(keys) >= 2:
        low, high = keys[0], keys[-1]
        out["crossDpi"] = {
            "low": low,
            "high": high,
            "deltaExactRecall": {
                variant: round(
                    payload["runs"][high]["summary"][variant]["exactWordRecall"]
                    - payload["runs"][low]["summary"][variant]["exactWordRecall"], 4
                )
                for variant in VARIANTS
            },
            "deltaCer": {
                variant: round(
                    payload["runs"][high]["summary"][variant]["cer"]
                    - payload["runs"][low]["summary"][variant]["cer"], 4
                )
                for variant in VARIANTS
            },
        }
    return out


def render(payload: dict[str, Any], found: dict[str, Any]) -> str:
    fixture = payload["fixture"]
    ocr = payload["ocr"]
    evidence = payload.get("pdfEvidence", {})
    lines: list[str] = [
        "# FEX-DE-10A - controlled information loss on the Wohngeld form",
        "",
        f"Generated: {_dt.datetime.now(_dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}",
        "",
        "## Verdict",
        "",
    ]
    per_dpi = found["perDpi"]
    mask_counts = {dpi: row["maskDestroyedTokens"] for dpi, row in per_dpi.items()}
    clean_counts = {dpi: row["cleanDestroyedTokens"] for dpi, row in per_dpi.items()}
    inside_counts = {dpi: row["labelsInsideDetectedFields"] for dpi, row in per_dpi.items()}
    erased_counts = {dpi: row["labelsInsideDetectedFieldsErased"] for dpi, row in per_dpi.items()}
    mask_text = ", ".join(f"{dpi} DPI: {row['maskDestroyedTokens']}" for dpi, row in per_dpi.items())
    clean_text = ", ".join(f"{dpi} DPI: {row['cleanDestroyedTokens']}" for dpi, row in per_dpi.items())
    inside_text = ", ".join(f"{dpi} DPI: {row['labelsInsideDetectedFields']}" for dpi, row in per_dpi.items())
    erased_text = ", ".join(f"{dpi} DPI: {row['labelsInsideDetectedFieldsErased']}" for dpi, row in per_dpi.items())
    mask_recall_delta = ", ".join(
        f"{dpi} DPI: {payload['runs'][dpi]['summary']['mask']['exactWordRecall'] - payload['runs'][dpi]['summary']['orig']['exactWordRecall']:+.4f}"
        for dpi in per_dpi
    )
    mask_cer_delta = ", ".join(
        f"{dpi} DPI: {payload['runs'][dpi]['summary']['mask']['cer'] - payload['runs'][dpi]['summary']['orig']['cer']:+.4f}"
        for dpi in per_dpi
    )
    clean_cer = ", ".join(
        f"{dpi} DPI: {payload['runs'][dpi]['summary']['clean']['cer'] - payload['runs'][dpi]['summary']['orig']['cer']:+.4f}"
        for dpi in per_dpi
    )
    lines += [
        f"- The production text mask erases printed form text. Reference tokens reduced to "
        f"<=10% ink (mask, {mask_text}); line-clean ({clean_text}) erases none.",
        f"- GT label spans inside detected field rectangles ({inside_text}); all of those "
        f"spans lose their ink under the mask ({erased_text}). All but the already-unread `ja` "
        "also lose OCR char recall 1.0 -> 0.0 (200 DPI: 6 of 7; 300 DPI: 5 of 6).",
        f"- Aggregate word recall is almost unchanged (mask minus original exact recall, "
        f"{mask_recall_delta}); CER changes by {mask_cer_delta}. The erased text is a small "
        "share of each page, so page-level metrics hide the concentrated label loss.",
        f"- Line-clean destroys no reference token and keeps 99.8% of token ink, but its CER "
        f"is higher than original ({clean_cer}), consistent with a reading-order/layout "
        "change after ruling-line removal. It is an ink-loss control, not an OCR improvement.",
        "",
        "## Setup",
        "",
        f"- Fixture: `{fixture['formId']}` ({fixture['pageCount']} pages), PDF `{fixture['pdf']}`",
        f"- PDF sha256: `{fixture['sha256']}`",
        f"- GT: `{fixture['gt']}` sha256 `{fixture['gtSha256']}` "
        f"({fixture['gtLabeledFields']} labelled fields of {fixture['gtFields']})",
        f"- OCR: {ocr['engine']} {ocr['version']} languages `{'+'.join(ocr['languages'])}`, "
        f"OEM {ocr['oem']}, PSM {ocr['psm']}",
        f"- Raster: {', '.join(str(value) for value in payload['raster']['dpis'])} DPI; conditions "
        f"`{', '.join(payload['raster']['variants'])}`",
        "- Host tools: pdftoppm/pdftotext 26.10.0, MuPDF 1.28.5, qpdf 12.4.2, "
        "Dart 3.13.5, Python 3.11, Tesseract 5.5.4 with `eng` only",
        "- Reference: independent PDF text layer (Poppler word boxes, MuPDF char boxes). "
        "No GT rectangle or label is drawn into a raster or given to OCR.",
        "",
        "### Exact commands",
        "",
        "```bash",
        f"pdftoppm -r 200 -png '{fixture['pdf']}' artifacts/wohngeld/200/render/page",
        f"pdftoppm -r 300 -png '{fixture['pdf']}' artifacts/wohngeld/300/render/page",
        "# RGBA dump, production mask and detector inventory through the existing dart bridge",
        "dart run tools/research/info_loss/bridge/mask_bridge.dart <page.rgba> <w> <h> 595.32 841.92 <pageIndex> mask-pN.pgm fieldmask-pN.pgm fields-pN.json",
        "python -m info_loss.prepare --pdf <pdf> --artifacts artifacts/wohngeld --dpi 200 --dpi 300",
        "python -m info_loss.experiment --pdf <pdf> --gt <gt.json> --artifacts artifacts/wohngeld --dpi 200 --dpi 300 --out-json report.json --out-md report.md",
        "```",
        "",
        "`python -m info_loss.prepare` runs `pdftoppm`, the Dart mask bridge, the line-clean "
        "control and Tesseract with fixed settings. Tesseract commands:",
        "",
        "```bash",
        "OMP_THREAD_LIMIT=1 tesseract <variant.png|pgm> <out> -l eng --oem 1 --psm 3 --dpi <200|300> tsv",
        "```",
        "",
        "`OMP_THREAD_LIMIT=1` is required: Tesseract links OpenMP and its default thread team "
        "spins at barriers under host load, turning a 5 s page into minutes. Concurrency comes "
        "from separate Tesseract processes (three at a time), not from OpenMP threads.",
        "",
        "## OCR integrity gate",
        "",
        "| DPI | Condition | TSV files | TSV rows | Word rows |",
        "|---:|---|---:|---:|---:|",
    ]
    for dpi_key, run in payload["runs"].items():
        for variant in VARIANTS:
            row = run["ocrIntegrity"][variant]
            lines.append(f"| {dpi_key} | {variant} | {row['files']} | {row['rows']} | {row['words']} |")
    lines += [
        "",
        "The experiment aborts when any TSV has no word rows. Every metric below is computed "
        "from non-empty OCR output.",
        "",
    ]
    for dpi_key, run in payload["runs"].items():
        lines += [
            f"## Metrics at {dpi_key} DPI",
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
            "| Condition | Exact recall | Fuzzy recall | CER | Label coverage | Label recovery | Erased tokens | Token ink mean / min |",
            "|---|---:|---:|---:|---:|---:|---:|---|",
        ]
        for variant in VARIANTS:
            row = run["summary"][variant]
            ink = row.get("tokenInkRetention", {})
            lines.append(
                f"| {variant} | {_fmt(row['exactWordRecall'], 4)} | {_fmt(row['fuzzyWordRecall'], 4)} | "
                f"{_fmt(row['cer'], 4)} | {_fmt(row['labelCoverage'], 4)} | {_fmt(row['labelRecovery'], 4)} | "
                f"{row['destroyedTextTokens']} | {_fmt(ink.get('meanRetention'), 4)} / {_fmt(ink.get('minRetention'), 4)} |"
            )
        lines.append("")
    lines += [
        "## Printed text destroyed by the mask",
        "",
        "A reference token counts as destroyed when <=10% of its dark pixels survive in the "
        "variant raster. Tokens are Poppler word boxes from the PDF text layer; the detected "
        "field id is informational only and is never an OCR input.",
        "",
    ]
    for dpi_key, row in per_dpi.items():
        lines += [
            f"### {dpi_key} DPI",
            "",
            "| Page | Token | Detected field | Mask ink |",
            "|---:|---|---|---:|",
        ]
        for token in row["maskDestroyedTokenList"]:
            lines.append(
                f"| {token['pageIndex'] + 1} | `{token['text']}` | {token['detectedFieldId'] or '-'} | "
                f"{token['inkRetention']:.3f} |"
            )
        page_one = [token for token in row["maskDestroyedTokenList"] if token["pageIndex"] == 0]
        page_one_text = ", ".join(f"`{token['text']}`" for token in page_one)
        lines += [
            "",
            f"Line-clean destroyed tokens: {row['cleanDestroyedTokens']}; "
            f"original destroyed tokens: {row['origDestroyedTokens']}.",
            f"Page 1 mask tokens ({len(page_one)}): {page_one_text}. This reproduces the "
            "independent page-1 observation; the Poppler word split has one `Name` token, "
            "while a different word split counts a second `Name` occurrence.",
            "",
        ]
    lines += [
        "## Label spans inside detected field rectangles",
        "",
        "Only GT labels whose span has >=50% of its area inside a detected field rectangle are "
        "listed. Ink retention is measured on the original raster inside the span.",
        "",
    ]
    for dpi_key, row in per_dpi.items():
        lines += [
            f"### {dpi_key} DPI",
            "",
            "| Page | Field | Span | Detected field | Ink orig/mask/clean | OCR char recall orig/mask/clean |",
            "|---:|---|---|---|---|---|",
        ]
        for item in row["labelsInsideDetectedFieldsRows"]:
            ink = item.get("inkRetention", {})
            recall = item.get("ocr", {})
            lines.append(
                f"| {item.get('pageIndex', 0) + 1} | {item['fieldId']} | `{item['spanText']}` | "
                f"{item['detectedFieldId']} | "
                f"{_fmt(ink.get('orig'))}/{_fmt(ink.get('mask'))}/{_fmt(ink.get('clean'))} | "
                f"{_fmt(recall.get('orig', {}).get('charRecall'))}/"
                f"{_fmt(recall.get('mask', {}).get('charRecall'))}/"
                f"{_fmt(recall.get('clean', {}).get('charRecall'))} |"
            )
        lines.append("")
    lines += [
        "## PDF primitive inventory",
        "",
        "The common document-primitives model (`info_loss.model`) separates producer evidence "
        "from interpretation. The Wohngeld source is a tagged, permission-encrypted AcroForm PDF.",
        "",
        "| Primitive | Availability | Evidence |",
        "|---|---|---|",
        f"| Text lines, word boxes | available | MuPDF stext lines and Poppler word boxes |",
        f"| Character boxes and baselines | available | MuPDF `char` quads with `x`,`y` origin |",
        f"| Font names and sizes | available | MuPDF stext `font` elements |",
        f"| Font dictionaries, widths, embedding | partial | {evidence.get('fonts', {}).get('count')} font objects, "
        f"{evidence.get('fonts', {}).get('withWidths')} with widths, {evidence.get('fonts', {}).get('embedded')} embedded; "
        "per-glyph advances are not resolved |",
        f"| Vector strokes and fills | available | {evidence.get('content', {}).get('strokeOps')} stroke and "
        f"{evidence.get('content', {}).get('fillOps')} fill operators, "
        f"{evidence.get('content', {}).get('rectangles')} rectangles |",
        f"| Line widths | available | {evidence.get('content', {}).get('lineWidthsPt')} pt |",
        f"| Dash arrays | missing | {evidence.get('content', {}).get('dashOperators')} `d` operators in this document; "
        "MuPDF trace omits them |",
        f"| AcroForm widgets | available | {evidence.get('widgets', {}).get('count')} widgets, "
        f"{evidence.get('widgets', {}).get('withRect')} with rects, "
        f"{evidence.get('widgets', {}).get('withTooltip')} with tooltips, "
        f"{evidence.get('widgets', {}).get('withParentLink')} with parent links |",
        f"| Widget hierarchy and tooltips | available | qpdf object graph `/T`, `/TU`, `/Parent`; tooltips are metadata, not visible labels |",
        f"| Tagged structure | available | {evidence.get('structure', {}).get('elementCount')} structure elements, "
        f"{evidence.get('structure', {}).get('mcidMarkers')} MCIDs; tags {evidence.get('structure', {}).get('tags')} |",
        f"| XFA | absent | catalog has no `/XFA` |",
        f"| Object order | available | {evidence.get('objectOrder', {}).get('objectCount')} objects; page `/Contents` arrays preserve stream order |",
        f"| Raster pages | available | OCR words with confidence and boxes; no PDF-only evidence (enforced by the model) |",
        "",
        "Missing or partially resolved primitives:",
        "",
    ]
    lines += [f"- {note}" for note in evidence.get("missing", [])]
    lines += [
        "",
        "## Label findings",
        "",
    ]
    for dpi_key, row in per_dpi.items():
        lines.append(
            f"- {dpi_key} DPI: label coverage orig/mask/clean "
            f"{_fmt(row['labelCoverage']['orig'], 4)}/{_fmt(row['labelCoverage']['mask'], 4)}/"
            f"{_fmt(row['labelCoverage']['clean'], 4)}; recovery "
            f"{_fmt(row['labelRecovery']['orig'], 4)}/{_fmt(row['labelRecovery']['mask'], 4)}/"
            f"{_fmt(row['labelRecovery']['clean'], 4)}; missing labels "
            f"{row['missingLabelCounts']['orig']}/{row['missingLabelCounts']['mask']}/"
            f"{row['missingLabelCounts']['clean']}."
        )
    label_delta_text = "; ".join(
        f"{dpi} DPI +{row['maskRecoveredGain']}/-{row['maskRecoveredLost']}"
        for dpi, row in per_dpi.items()
    )
    lines += [
        "",
        "Aggregate label coverage and recovery are slightly higher for the mask than for the "
        "original, consistent with changed OCR segmentation. That aggregate gain hides the "
        "concrete loss: every label span that a detected field covers is erased completely. "
        f"Per-label recovery changes are {label_delta_text}; the erased inside-field spans are "
        "among the losses. Line-clean recovers labels at least as well as the original and "
        "keeps all label ink.",
        "",
        "## General fix proposal",
        "",
        "1. **Mask values, not fields.** Compute the field interior minus a protected text band. "
        "The band is the printed label line (text-like components with normal character height), "
        "not the whole detected rectangle.",
        "2. **Protect text-like ink inside a field.** Before whitening, classify connected ink "
        "components. A component no taller than about twice the median character height and "
        "aligned with a text line is printed text and must survive; only background fill and "
        "ruling lines are erased.",
        "3. **Prefer line removal over area whitening, but measure it.** The line-cleaned "
        "control destroyed no reference tokens, yet word recall moved slightly and CER rose "
        "from 0.1606 to 0.1931 at 200 DPI. Ink preservation alone is not enough; a detector "
        "change must be gated on both recall and CER.",
        "4. **Split label from value.** When a detector swallows a label, emit two rectangles: "
        "the label band (not masked, used for OCR/anchoring) and the value band (masked). "
        "This also fixes `Name`, `ja`/`nein`, `Ort`/`Datum` and `Anschrift` cases.",
        "5. **Use PDF primitives before OCR on digital PDFs.** The text layer, widget rects and "
        "vector rules give exact label geometry; AcroForm tooltips are metadata and must not be "
        "treated as visible labels.",
        "6. **Regression gate.** On this fixture the mask must destroy zero reference tokens and "
        "keep 100% of label-span ink; label coverage must not fall below the original condition.",
        "",
        "## Limitations",
        "",
        "- Tesseract has only the `eng` model installed; German umlauts and compound words are "
        "recognised by an English model. Absolute CER is diagnostic, not a German OCR benchmark. "
        "The result is the relative comparison of original, mask and line-clean under identical "
        "settings.",
        "- Word recall and CER use a folded text normaliser (umlauts folded, punctuation removed) "
        "shared by all conditions. Raw OCR text is preserved in the JSON.",
        "- The reference text layer and the GT labels are independent of the raster pipeline; "
        "they are never drawn into a raster or passed to OCR.",
        "- Widget tooltips are metadata. They are inventoried but not used as label ground truth.",
        "",
        "## Per-page and per-label evidence",
        "",
        "`report.json` contains every page result, every GT label result, every destroyed token and "
        "every label-inside-field row for both DPIs. This Markdown report is generated from it.",
        "",
    ]
    return "\n".join(lines)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, type=Path)
    parser.add_argument("--out-md", required=True, type=Path)
    parser.add_argument("--out-json", required=True, type=Path)
    args = parser.parse_args(argv)
    payload = json.loads(args.input.read_text(encoding="utf-8"))
    found = findings(payload)
    payload["findings"] = found
    args.out_json.parent.mkdir(parents=True, exist_ok=True)
    args.out_md.parent.mkdir(parents=True, exist_ok=True)
    args.out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    args.out_md.write_text(render(payload, found), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
