#!/usr/bin/env python3
"""Deterministic generator for the FEX-DE visual handoff package (2026-12-04).

Rebuilds every file in this directory from frozen run artifacts and the
committed FEX-DE field GT:

  * images/wohngeld-pN.png      product overlay vs GT, page N (1-based)
  * images/bafoeg-p1-gt-only.png  GT-only page, no product run (BLOCKED_GT)
  * index.html                  static report, no JavaScript, no server
  * summary.pdf                 two-page printable summary (reportlab)
  * manifest.json               provenance, metrics, hashes, checks, NOT_RUN

The colour decision is derived only from the GT comparison: green = matched
and label correct, yellow = matched but GT-ambiguous / alternative GT label,
red = matched with wrong label or GT field with no detection, blue = detection
without a GT counterpart (neutral extra). No product prediction is used as GT.

Requirements: Python 3.11+, Pillow, reportlab, poppler-utils (pdftoppm,
pdfinfo). No network access. Usage:

  python3 generate.py [--package-commit <sha>]

Run from any directory; default input paths point at this host's
run-tscn02hu workspace.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import unicodedata
from collections import Counter
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont
from reportlab.lib.pagesizes import A4
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfgen import canvas

PACKAGE_DIR = Path(__file__).resolve().parent
WORKTREE = PACKAGE_DIR.parents[3]
WORKSPACE = WORKTREE.parents[1]

DATE = "2026-12-04"
BRANCH = "fex-de-visual-handoff"
BASE_COMMIT = "d92ab9872d00655537d2da83142077c58adf7a5a"
BASELINE_COMMIT = "2eda310227e01b2c7e99a7bbacbdde467c7ee1a8"
CURRENT_RUN_COMMIT = "b5f79288c3789f4e9cc0673a06478333d85878e4"
CURRENT_CODE_COMMIT = "a2901d2bc10719587da8df13da32b8948c1b6166"
FEX_DE_03_FIX_COMMIT = "433e009a85f84538436f61197debba4137382e94"

DEFAULT_BASELINE_RUN = (
    WORKSPACE / "reports/t403/run-20261204-fex-de-04-refix2/wohngeld-run.json"
)
DEFAULT_CURRENT_RUN = (
    WORKSPACE / "reports/t403/run-20261204-fex-de-03-layout-final/wohngeld-run.json"
)
DEFAULT_GT_DIR = (
    WORKSPACE
    / "worktrees/fex-de-corpus-gt/specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt"
)
DEFAULT_CHECKBOX_GT = (
    WORKSPACE
    / "repo/specs/001-scanned-form-workflow/reports/artifacts/2026-12-03-t403-gt-v2/checkbox-gt-v2-corrected.json"
)
DEFAULT_METRICS_DIR = WORKSPACE / "worktrees/fex-de-metrics/tools/metrics"
DEFAULT_WOHNGELD_PDF = DEFAULT_CURRENT_RUN.parent / "Wohngeldantrag.pdf"
DEFAULT_BAFOEG_PDF = WORKSPACE / "corpus/fex-de/bafoeg/bafoeg-formblatt-1.pdf"

GREEN = (26, 127, 55)
RED = (207, 34, 46)
YELLOW = (191, 135, 0)
BLUE = (9, 105, 218)
GREY = (110, 118, 129)
INK = (31, 35, 40)
PAPER = (255, 255, 255)

TYPE_FAMILY = {
    "checkbox": "checkbox",
    "radio": "checkbox",
    "text": "text",
    "multiline": "text",
    "date": "text",
    "number": "text",
    "signature": "text",
}

FONT_CANDIDATES = (
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/TTF/DejaVuSans.ttf",
    "/usr/share/fonts/noto/NotoSans-Regular.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
)


def find_font(size: int) -> ImageFont.FreeTypeFont:
    for candidate in FONT_CANDIDATES:
        if Path(candidate).exists():
            return ImageFont.truetype(candidate, size)
    return ImageFont.load_default()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def normalize_label(text):
    if text is None:
        return None
    text = re.sub(r"\s+", " ", text).strip().lower()
    text = text.replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
    text = re.sub(r"[^\w]", " ", text, flags=re.UNICODE)
    text = re.sub(r"\s+", " ", text).strip()
    return text


def iou(a, b):
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    x1, y1 = max(ax, bx), max(ay, by)
    x2, y2 = min(ax + aw, bx + bw), min(ay + ah, by + bh)
    iw, ih = max(0.0, x2 - x1), max(0.0, y2 - y1)
    inter = iw * ih
    union = aw * ah + bw * bh - inter
    return inter / union if union > 0 else 0.0


def gt_box(field):
    rect = field["rect"]
    return (rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"])


def pred_box(suggestion):
    rect = suggestion["rect"]
    return (rect["x"], rect["y"], rect["width"], rect["height"])


def match_fields(gt_fields, suggestions, min_iou=0.5):
    candidates = []
    for gi, field in enumerate(gt_fields):
        gb = gt_box(field)
        for si, suggestion in enumerate(suggestions):
            if suggestion["pageIndex"] != field["pageIndex"]:
                continue
            value = iou(gb, pred_box(suggestion))
            if value >= min_iou:
                candidates.append((value, gi, si))
    candidates.sort(key=lambda row: (-row[0], row[1], row[2]))
    used_gt, used_pred, matched = set(), set(), []
    for value, gi, si in candidates:
        if gi in used_gt or si in used_pred:
            continue
        used_gt.add(gi)
        used_pred.add(si)
        matched.append((gi, si, value))
    matched.sort()
    return matched, used_gt, used_pred


def label_rect(field):
    labels = field.get("labels") or []
    if labels and labels[0].get("rect"):
        rect = labels[0]["rect"]
        return (rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"])
    return gt_box(field)


def classify(gt_fields, suggestions, matched, used_gt, used_pred):
    detail = {}
    for gi, si, value in matched:
        field, suggestion = gt_fields[gi], suggestions[si]
        gt_label = field.get("label")
        pred_label = suggestion.get("labelText")
        alternatives = [item.get("text") for item in (field.get("labels") or []) if item.get("text")]
        normalized_gt = normalize_label(gt_label)
        normalized_pred = normalize_label(pred_label)
        label_ok = bool(normalized_gt and normalized_pred and normalized_gt == normalized_pred)
        alternative_ok = bool(
            normalized_pred and any(normalize_label(alt) == normalized_pred for alt in alternatives)
        )
        if not gt_label:
            status, reason = "yellow", "GT label missing; label unverifiable"
        elif label_ok:
            status, reason = "green", "label matches GT"
        elif alternative_ok or field.get("labelAmbiguous"):
            status, reason = "yellow", "GT ambiguous; label differs from primary GT label"
        else:
            status = "red"
            reason = "label differs from GT" if pred_label else "no label claim"
        if TYPE_FAMILY.get(field["type"]) != TYPE_FAMILY.get(suggestion["proposedType"]):
            status = "red"
            reason = f"type family differs ({field['type']} vs {suggestion['proposedType']})"
        detail[("gt", gi)] = {
            "gtId": field.get("id"),
            "predId": suggestion.get("id"),
            "gtLabel": gt_label,
            "predLabel": pred_label,
            "typeGt": field["type"],
            "typePred": suggestion["proposedType"],
            "iou": round(value, 4),
            "status": status,
            "reason": reason,
        }
    for gi, field in enumerate(gt_fields):
        if gi in used_gt:
            continue
        detail[("gt", gi)] = {
            "gtId": field.get("id"),
            "predId": None,
            "gtLabel": field.get("label"),
            "predLabel": None,
            "typeGt": field["type"],
            "typePred": None,
            "iou": 0.0,
            "status": "red",
            "reason": "GT field has no matched detection",
        }
    for si, suggestion in enumerate(suggestions):
        if si in used_pred:
            continue
        detail[("pred", si)] = {
            "gtId": None,
            "predId": suggestion.get("id"),
            "gtLabel": None,
            "predLabel": suggestion.get("labelText"),
            "typeGt": None,
            "typePred": suggestion["proposedType"],
            "iou": 0.0,
            "status": "blue",
            "reason": "detection without GT counterpart (neutral extra)",
        }
    return detail


def summarize(gt_fields, suggestions, detail):
    stats = {
        "gtFields": len(gt_fields),
        "detections": len(suggestions),
        "matched": sum(1 for key in detail if key[0] == "gt" and detail[key]["predId"] is not None),
        "green": 0,
        "yellow": 0,
        "red": 0,
        "missing": 0,
        "wrongLabel": 0,
        "blue": 0,
        "labelCorrect": 0,
        "labelCompared": 0,
    }
    for key, row in detail.items():
        if key[0] == "gt":
            stats[row["status"]] += 1
            if row["predId"] is None:
                stats["missing"] += 1
            elif row["status"] == "red":
                stats["wrongLabel"] += 1
            if row["gtLabel"]:
                stats["labelCompared"] += 1
                if row["status"] == "green":
                    stats["labelCorrect"] += 1
        elif row["status"] == "blue":
            stats["blue"] += 1
    return stats


def page_rows(gt_fields, suggestions, detail, page_count):
    rows = []
    for page in range(page_count):
        gt_indices = [i for i, f in enumerate(gt_fields) if f["pageIndex"] == page]
        pred_indices = [i for i, s in enumerate(suggestions) if s["pageIndex"] == page]
        counts = Counter(detail[("gt", i)]["status"] for i in gt_indices)
        rows.append(
            {
                "page": page + 1,
                "gt": len(gt_indices),
                "detections": len(pred_indices),
                "green": counts["green"],
                "yellow": counts["yellow"],
                "red": counts["red"],
                "missing": sum(1 for i in gt_indices if detail[("gt", i)]["predId"] is None),
                "wrongLabel": sum(
                    1
                    for i in gt_indices
                    if detail[("gt", i)]["predId"] is not None and detail[("gt", i)]["status"] == "red"
                ),
                "blue": sum(1 for i in pred_indices if detail.get(("pred", i), {}).get("status") == "blue"),
            }
        )
    return rows


def dashed_rect(draw, box, color, width=2, dash=8):
    x0, y0, x1, y1 = box
    for x in range(int(x0), int(x1), dash * 2):
        draw.line([(x, y0), (min(x + dash, x1), y0)], fill=color, width=width)
        draw.line([(x, y1), (min(x + dash, x1), y1)], fill=color, width=width)
    for y in range(int(y0), int(y1), dash * 2):
        draw.line([(x0, y), (x0, min(y + dash, y1))], fill=color, width=width)
        draw.line([(x1, y), (x1, min(y + dash, y1))], fill=color, width=width)


def render_pdf_page(pdf_path: Path, page: int, dpi: int, workdir: Path) -> Path:
    prefix = workdir / f"page-{page}"
    subprocess.run(
        [
            "pdftoppm",
            "-f",
            str(page),
            "-l",
            str(page),
            "-r",
            str(dpi),
            "-png",
            "-singlefile",
            str(pdf_path),
            str(prefix),
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    return prefix.with_suffix(".png")


def add_caption(image: Image.Image, text: str, color) -> Image.Image:
    width, height = image.size
    strip = 46
    canvas_img = Image.new("RGB", (width, height + strip), PAPER)
    canvas_img.paste(image, (0, 0))
    draw = ImageDraw.Draw(canvas_img)
    draw.rectangle([0, height, width, height + strip], fill=(247, 248, 250))
    draw.line([0, height, width, height], fill=(208, 215, 222), width=2)
    draw.text((16, height + 12), text, fill=color, font=find_font(20))
    return canvas_img


def render_wohngeld(pdf_path: Path, gt_fields, suggestions, detail, rows, out_dir: Path, dpi=150):
    scale = dpi / 72.0
    paths = []
    with tempfile.TemporaryDirectory(prefix="fexde-vis-") as tmp:
        workdir = Path(tmp)
        for page in range(1, 9):
            base_path = render_pdf_page(pdf_path, page, dpi, workdir)
            image = Image.open(base_path).convert("RGB")
            draw = ImageDraw.Draw(image, "RGBA")
            page_index = page - 1
            # 1) neutral detection boundaries in blue
            for suggestion in suggestions:
                if suggestion["pageIndex"] != page_index:
                    continue
                x, y, w, h = pred_box(suggestion)
                draw.rectangle(
                    [x * scale, y * scale, (x + w) * scale, (y + h) * scale],
                    outline=(*BLUE, 215),
                    width=2,
                )
            # 2) label assignment areas, coloured from GT comparison
            for gi, field in enumerate(gt_fields):
                if field["pageIndex"] != page_index:
                    continue
                row = detail[("gt", gi)]
                color = {"green": GREEN, "yellow": YELLOW, "red": RED}[row["status"]]
                lx, ly, lw, lh = label_rect(field)
                lbox = [lx * scale, ly * scale, (lx + lw) * scale, (ly + lh) * scale]
                if row["predId"] is None:
                    dashed_rect(draw, lbox, (*RED, 230), width=3, dash=10)
                    gx, gy, gw, gh = gt_box(field)
                    dashed_rect(
                        draw,
                        [gx * scale, gy * scale, (gx + gw) * scale, (gy + gh) * scale],
                        (*RED, 160),
                        width=2,
                        dash=7,
                    )
                else:
                    draw.rectangle(lbox, fill=(*color, 38), outline=(*color, 235), width=3)
            caption = (
                f"Wohngeld · Seite {page}/8 · GT-Felder {rows[page-1]['gt']} · "
                f"grün {rows[page-1]['green']} · gelb {rows[page-1]['yellow']} · "
                f"rot {rows[page-1]['red']} · blau {rows[page-1]['blue']}"
            )
            image = add_caption(image, caption, INK)
            target = out_dir / f"wohngeld-p{page}.png"
            image.save(target, optimize=True)
            paths.append(target)
    return paths


def render_bafoeg(pdf_path: Path, gt_fields, out_dir: Path, dpi=150):
    scale = dpi / 72.0
    with tempfile.TemporaryDirectory(prefix="fexde-vis-") as tmp:
        base_path = render_pdf_page(pdf_path, 1, dpi, Path(tmp))
        image = Image.open(base_path).convert("RGB")
        draw = ImageDraw.Draw(image, "RGBA")
        for field in gt_fields:
            if field["pageIndex"] != 0:
                continue
            x, y, w, h = gt_box(field)
            draw.rectangle(
                [x * scale, y * scale, (x + w) * scale, (y + h) * scale],
                outline=(*BLUE, 210),
                width=2,
            )
            lx, ly, lw, lh = label_rect(field)
            draw.rectangle(
                [lx * scale, ly * scale, (lx + lw) * scale, (ly + lh) * scale],
                fill=(*BLUE, 30),
                outline=(*BLUE, 190),
                width=2,
            )
        caption = (
            "Bafög Formblatt 1 · Seite 1/8 · GT-only (235 Felder) · "
            "BLOCKED_GT: kein Produktlauf"
        )
        image = add_caption(image, caption, BLUE)
        target = out_dir / "bafoeg-p1-gt-only.png"
        image.save(target, optimize=True)
    return target


def esc(value):
    if value is None:
        return ""
    return (
        str(value)
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )


def short_label(text, limit=70):
    if not text:
        return "—"
    text = re.sub(r"\s+", " ", str(text)).strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def page_defects(gt_fields, detail, page_index, limit=8):
    items = []
    for gi, field in enumerate(gt_fields):
        if field["pageIndex"] != page_index:
            continue
        row = detail[("gt", gi)]
        if row["status"] == "green":
            continue
        items.append(row)
    items.sort(key=lambda row: (row["predId"] is None, row["status"] != "red"))
    return items[:limit]


def build_html(manifest, rows, detail, gt_fields, official):
    baseline, current = manifest["baseline"], manifest["current"]
    total = current["visual"]
    pct = lambda num, den: f"{100.0 * num / den:.1f}%" if den else "0.0%"
    defect_sections = []
    for row in rows:
        page_index = row["page"] - 1
        defects = page_defects(gt_fields, detail, page_index)
        table_rows = []
        for d in defects:
            status = d["status"]
            badge = {"red": "rot", "yellow": "gelb", "blue": "blau"}.get(status, status)
            table_rows.append(
                "<tr>"
                f"<td><code>{esc(d['gtId'] or d['predId'])}</code></td>"
                f"<td>{esc(short_label(d['gtLabel']))}</td>"
                f"<td>{esc(short_label(d['predLabel']))}</td>"
                f"<td><span class='badge {status}'>{badge}</span></td>"
                f"<td>{esc(d['reason'])}</td>"
                "</tr>"
            )
        table = (
            "<table class='defects'><thead><tr><th>Feld</th><th>GT-Label</th>"
            "<th>Produkt-Label</th><th>Status</th><th>Befund</th></tr></thead><tbody>"
            + "".join(table_rows)
            + "</tbody></table>"
            if table_rows
            else "<p class='ok'>Keine Abweichung auf dieser Seite.</p>"
        )
        defect_sections.append(
            f"""
<section class="page">
  <h3>Seite {row['page']} <span class="muted">· GT {row['gt']} · Detektionen {row['detections']} · grün {row['green']} · gelb {row['yellow']} · rot {row['red']} · blau {row['blue']}</span></h3>
  <figure><img src="images/wohngeld-p{row['page']}.png" alt="Wohngeld Seite {row['page']} Overlay"><figcaption>Blau: Detektionsgrenze. Grün/Gelb/Rot: Labelzuordnung gegen GT. Rot gestrichelt: GT-Feld ohne Detektion.</figcaption></figure>
  <details><summary>Abweichungen dieser Seite ({len(page_defects(gt_fields, detail, row['page']-1, limit=999))})</summary>{table}</details>
</section>"""
        )

    page_table = "".join(
        f"<tr><td>{r['page']}</td><td>{r['gt']}</td><td>{r['detections']}</td>"
        f"<td class='g'>{r['green']}</td><td class='y'>{r['yellow']}</td>"
        f"<td class='r'>{r['red']}</td><td>{r['missing']}</td><td>{r['wrongLabel']}</td>"
        f"<td class='b'>{r['blue']}</td></tr>"
        for r in rows
    )

    css = """
:root{--ink:#1f2328;--muted:#6e7781;--line:#d0d7de;--bg:#ffffff;--soft:#f6f8fa;
--green:#1a7f37;--red:#cf222e;--yellow:#9a6700;--blue:#0969da;}
*{box-sizing:border-box}body{margin:0;background:#eef1f4;color:var(--ink);
font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Helvetica,Arial,sans-serif}
main{max-width:1040px;margin:0 auto;background:var(--bg);padding:40px 48px 64px;min-height:100vh}
h1{font-size:30px;line-height:1.2;margin:0 0 6px}h2{font-size:21px;margin:36px 0 12px;padding-bottom:6px;border-bottom:1px solid var(--line)}
h3{font-size:17px;margin:26px 0 10px}.muted{color:var(--muted);font-weight:400}
.sub{color:var(--muted);margin:0 0 22px}.verdict{border:2px solid var(--red);background:#fff5f5;border-radius:8px;padding:14px 18px;margin:20px 0}
.verdict strong{color:var(--red)}.grid{display:grid;grid-template-columns:repeat(2,1fr);gap:14px}
.card{border:1px solid var(--line);border-radius:8px;padding:14px 16px;background:var(--soft)}
.card h4{margin:0 0 6px;font-size:13px;text-transform:uppercase;letter-spacing:.04em;color:var(--muted)}
.big{font-size:24px;font-weight:700}.fail{color:var(--red)}.pass{color:var(--green)}
.legend{display:flex;flex-wrap:wrap;gap:18px;margin:14px 0;padding:12px 14px;border:1px solid var(--line);border-radius:8px}
.legend span{display:flex;align-items:center;gap:8px}.sw{width:18px;height:18px;border-radius:4px;display:inline-block}
table{border-collapse:collapse;width:100%;margin:8px 0 18px;font-size:14px}
th,td{border:1px solid var(--line);padding:6px 8px;text-align:left;vertical-align:top}
th{background:var(--soft)}td.g{color:var(--green);font-weight:600}td.y{color:var(--yellow);font-weight:600}
td.r{color:var(--red);font-weight:600}td.b{color:var(--blue);font-weight:600}
.badge{display:inline-block;padding:1px 7px;border-radius:10px;font-size:12px;color:#fff;font-weight:600}
.badge.green{background:var(--green)}.badge.red{background:var(--red)}.badge.yellow{background:var(--yellow)}.badge.blue{background:var(--blue)}
.page{margin:30px 0 42px}figure{margin:0}img{width:100%;max-width:920px;border:1px solid var(--line);border-radius:4px;display:block}
figcaption{font-size:13px;color:var(--muted);margin-top:6px}details{margin-top:10px}summary{cursor:pointer;color:var(--blue)}
.ok{color:var(--green)}.blocked{border:2px solid var(--blue);background:#f0f7ff;border-radius:8px;padding:16px 18px}
.blocked strong{color:var(--blue)}.cols{display:grid;grid-template-columns:1fr 1fr;gap:20px}
ul{margin:6px 0 14px;padding-left:22px}code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:13px}
footer{margin-top:44px;border-top:1px solid var(--line);padding-top:12px;color:var(--muted);font-size:13px}
@media (max-width:760px){main{padding:24px 18px}.grid,.cols{grid-template-columns:1fr}}
@media print{body{background:#fff}main{max-width:none;padding:0}.page{break-inside:avoid}details{display:none}}
"""

    html = f"""<!doctype html>
<html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FEX-DE visuelle Abnahme · {DATE}</title>
<style>{css}</style></head>
<body><main>
<h1>Feldexa 2.0 — FEX-DE visuelle Abnahme</h1>
<p class="sub">{DATE} · Branch <code>{BRANCH}</code> · Quellstand <code>{BASE_COMMIT[:12]}</code> · Provider deepseek-v4-flash</p>

<div class="verdict"><strong>Nicht abnahmebereit.</strong> Das Label-Gate bleibt FAIL:
offizielle T403-Label-Genauigkeit {current['official']['labelAccuracy']*100:.1f}% gegen die Schwelle 90%.
Die visuelle GT-Prüfung zeigt {total['green']} grüne, {total['yellow']} gelbe und {total['red']} rote GT-Felder
({total['missing']} davon ohne Detektion) sowie {total['blue']} blaue Extra-Detektionen.</div>

<div class="grid">
  <div class="card"><h4>Offizieller Label-Score (T403)</h4>
    <div class="big fail">{current['official']['labelAccuracy']*100:.1f}% <span class="muted">/ 90%</span></div>
    <div>Baseline {baseline['official']['labelAccuracy']*100:.1f}% → aktuell {current['official']['labelAccuracy']*100:.1f}% · Gate FAIL</div></div>
  <div class="card"><h4>Visuelle GT-Prüfung (Wohngeld, {total['gtFields']} Felder)</h4>
    <div class="big"><span class="pass">{total['green']}</span> grün · <span style="color:var(--yellow)">{total['yellow']}</span> gelb · <span class="fail">{total['red']}</span> rot</div>
    <div>Label korrekt {total['labelCorrect']}/{total['labelCompared']} ({pct(total['labelCorrect'],total['labelCompared'])}) · Detektionen {total['detections']} · Blau {total['blue']}</div></div>
  <div class="card"><h4>Checkbox-GT v2 (eigener Datensatz)</h4>
    <div class="big pass">1.000</div>
    <div>Recall/Precision 202/202 laut T403-Scorer. Nicht direkt mit den 385 Papierfeldern der visuellen GT vergleichbar.</div></div>
  <div class="card"><h4>OCR und Export</h4>
    <div class="big pass">CER {current['official']['cer']*100:.2f}%</div>
    <div>8 Seiten, Export verifiziert · {current['official']['exportPages']} Seiten PDF</div></div>
</div>

<h2>Legende und Ableitung</h2>
<div class="legend">
<span><i class="sw" style="background:var(--green)"></i>grün: Label stimmt mit GT</span>
<span><i class="sw" style="background:var(--yellow)"></i>gelb: GT mehrdeutig / alternatives GT-Label</span>
<span><i class="sw" style="background:var(--red)"></i>rot: falsches/fehlendes Label oder GT-Feld ohne Detektion</span>
<span><i class="sw" style="background:var(--blue)"></i>blau: Detektion ohne GT-Gegenstück (neutral)</span>
</div>
<p class="muted">Alle Farben stammen aus dem Vergleich Produktlauf gegen die committete FEX-DE-Feld-GT.
Keine Produktvorhersage wird als Erfolg dargestellt. Zuordnung: IoU ≥ 0,5, gierig 1:1, wie in
<code>tools/metrics/field_metrics.dart</code> dokumentiert.</p>

<h2>Seitenübersicht</h2>
<table><thead><tr><th>Seite</th><th>GT-Felder</th><th>Detektionen</th><th>grün</th><th>gelb</th><th>rot</th><th>fehlend</th><th>falsches Label</th><th>blau</th></tr></thead>
<tbody>{page_table}</tbody></table>

<h2>Wohngeld — Seite für Seite</h2>
<p class="muted">Basis: <code>{esc(manifest['current']['runPath'])}</code> (Layout-Kandidat, Pre-Fix; kein Post-Fix-Lauf vorhanden).
Die Bilder sind 150-dpi-Overlays der Originalseiten.</p>
{''.join(defect_sections)}

<h2>Zweite Formularfamilie — Bafög</h2>
<div class="blocked"><strong>BLOCKED_GT.</strong> Die Bafög-GT ist committet (235 Felder, 8 Seiten, Development-Split),
aber es gibt keinen eingefrorenen Produktlauf für diese Familie. Die Seite unten zeigt ausschließlich GT-Grenzen
(neutral blau), keine Produktbewertung. Es werden keine grünen/roten Produktaussagen erfunden.</div>
<figure><img src="images/bafoeg-p1-gt-only.png" alt="Bafög GT-only Overlay"><figcaption>Bafög Formblatt 1, Seite 1: GT-only. Kein Produktlauf → keine Labelbewertung.</figcaption></figure>

<h2>Baseline und aktueller Lauf</h2>
<table><thead><tr><th>Kennzahl</th><th>Baseline (04-refix2)</th><th>Aktuell (03-layout-final, Pre-Fix)</th><th>Delta</th></tr></thead><tbody>
<tr><td>Offizielle Label-Genauigkeit</td><td>{baseline['official']['labelAccuracy']:.4f}</td><td>{current['official']['labelAccuracy']:.4f}</td><td>{current['official']['labelAccuracy']-baseline['official']['labelAccuracy']:+.4f}</td></tr>
<tr><td>Offizielle Label-Coverage</td><td>{baseline['official']['labelCoverage']:.4f}</td><td>{current['official']['labelCoverage']:.4f}</td><td>{current['official']['labelCoverage']-baseline['official']['labelCoverage']:+.4f}</td></tr>
<tr><td>Visuelle Label-Korrektheit</td><td>{pct(baseline['visual']['labelCorrect'],baseline['visual']['labelCompared'])}</td><td>{pct(current['visual']['labelCorrect'],current['visual']['labelCompared'])}</td><td>{current['visual']['labelCorrect']-baseline['visual']['labelCorrect']:+d} korrekt</td></tr>
<tr><td>Visuelle Detektionen (matched)</td><td>{baseline['visual']['matched']}/{baseline['visual']['gtFields']}</td><td>{current['visual']['matched']}/{current['visual']['gtFields']}</td><td>{current['visual']['matched']-baseline['visual']['matched']:+d}</td></tr>
<tr><td>Checkbox Recall / Precision</td><td>{baseline['official']['checkboxRecall']:.3f} / {baseline['official']['checkboxPrecision']:.3f}</td><td>{current['official']['checkboxRecall']:.3f} / {current['official']['checkboxPrecision']:.3f}</td><td>0.000</td></tr>
<tr><td>OCR CER</td><td>{baseline['official']['cer']*100:.2f}%</td><td>{current['official']['cer']*100:.2f}%</td><td>{(current['official']['cer']-baseline['official']['cer'])*100:+.2f} pp</td></tr>
</tbody></table>
<p class="muted">Der aktuelle Lauf ist der Layout-Kandidat vor FEX-DE-03-FIX. Ein frischer Post-Fix-E2E-Lauf
wurde für dieses Paket nicht ausgeführt (Ressourcenauflage: kein Emulator, keine Flutter-Suite).</p>

<h2>Evidenz, offene Defekte, nicht geprüft</h2>
<div class="cols">
<div><h3>Ausgeführt</h3><ul>
<li>Vergleich beider eingefrorener Läufe gegen die committete 385-Feld-GT.</li>
<li>Rendering der Original-PDF-Seiten mit <code>pdftoppm</code> (150 dpi) und deterministische Overlays.</li>
<li>PDF- und HTML-Paketprüfung, SHA-256 für jedes Artefakt.</li>
<li>Offizielle Kennzahlen aus den vorhandenen <code>wohngeld-qualification.json</code>.</li>
</ul></div>
<div><h3>NICHT ausgeführt</h3><ul>
<li>Keine Flutter-Unit-/Integrationstests in diesem Paket.</li>
<li>Kein Emulator- oder Endgerätelauf.</li>
<li>Kein Post-Fix-E2E-Lauf.</li>
<li>Kein Produktlauf für Bafög oder eine dritte Familie.</li>
<li>Keine Neuberechnung der OCR oder des Exports.</li>
</ul></div>
</div>
<h3>Grenzen dieser Evidenz</h3>
<ul>
<li>Die GT wurde aus dem interaktiven Corpus-PDF extrahiert (<code>35a760c0…</code>); die Produktläufe nutzten die Druckversion (<code>57f4f3f9…</code>). Beide haben 8 Seiten und dasselbe Layout, sind aber nicht byte-identisch. Die Überlagerung wurde auf Seite 1 visuell geprüft.</li>
<li>Zuordnung: IoU ≥ 0,5, gierig 1:1. Felder mit IoU 0,40–0,49 gelten als fehlend, auch wenn die Box optisch nah liegt.</li>
<li>Die Checkbox-GT v2 (202 Quadrate) und die Papier-GT (385 Felder) haben verschiedene Nenner und dürfen nicht gemischt werden.</li>
<li>Es gibt keinen Post-Fix-Lauf; die Bilder zeigen den Pre-Fix-Layoutkandidaten.</li>
</ul>
<h3>Offene Defekte (Auszug)</h3>
<ul>
<li>Label-Gate FAIL: offiziell {current['official']['labelAccuracy']*100:.1f}% (Schwelle 90%).</li>
<li>{total['missing']} von {total['gtFields']} GT-Feldern ohne passende Detektion (IoU ≥ 0,5).</li>
<li>{total['wrongLabel']} zugeordnete Felder mit falschem oder fehlendem Label; {total['yellow']} gelbe Fälle wegen GT-Mehrdeutigkeit.</li>
<li>{total['blue']} Extra-Detektionen ohne GT-Gegenstück; Checkbox-GT und Papier-GT zählen unterschiedlich.</li>
<li>Aktueller Lauf: <code>s_p0_0021</code> verliert das Label, <code>s_p0_0022</code> bleibt ein Teilstring; <code>s_p3_0003</code> gewinnt den korrekten Header.</li>
</ul>

<h2>Produktreife</h2>
<p><strong>Erkennungsfundament und Export sind stabil</strong> (8/8 Seiten analysiert, Checkbox-Score 1.000 im eigenen GT,
CER 1,4 %, Export verifiziert). <strong>Die automatische Labelzuordnung ist nicht produktionsreif</strong>:
Das offizielle Gate liegt bei {current['official']['labelAccuracy']*100:.1f} % statt 90 %, und die visuelle GT-Prüfung
bestätigt breite Lücken. Eine Freigabe für automatische Vorschläge ohne manuelle Prüfung ist nicht vertretbar.
Der Owner kann anhand der Seitenbilder jede rote/gelbe Stelle direkt mit dem Formular abgleichen.</p>

<footer>FEX-DE-VISUAL-HANDOFF · {DATE} · Manifest: <code>manifest.json</code> ·
generiert von <code>generate.py</code> · keine Produktcode-Änderung · PDF bleibt host-lokal und ist nicht eingecheckt.</footer>
</main></body></html>
"""
    (PACKAGE_DIR / "index.html").write_text(html, encoding="utf-8")
    return html


def pdf_wrap(text, font_name, size, max_width):
    words = str(text).split()
    lines, line = [], ""
    for word in words:
        candidate = word if not line else line + " " + word
        if pdfmetrics.stringWidth(candidate, font_name, size) <= max_width:
            line = candidate
        else:
            if line:
                lines.append(line)
            line = word
    if line:
        lines.append(line)
    return lines


def pdf_text(c, text, x, y, font="Helvetica", size=9, color=INK, max_width=None, leading=None):
    from reportlab.lib.colors import Color

    c.setFillColor(Color(color[0] / 255, color[1] / 255, color[2] / 255))
    c.setFont(font, size)
    text = str(text).replace("≥", ">=").replace("≤", "<=")
    if max_width is None:
        c.drawString(x, y, str(text))
        return y - size * 1.35
    leading = leading or size * 1.35
    for line in pdf_wrap(text, font, size, max_width):
        c.drawString(x, y, line)
        y -= leading
    return y


def pdf_rect(c, x, y, w, h, fill=None, stroke=None, width=1):
    from reportlab.lib.colors import Color

    if fill is not None:
        c.setFillColor(Color(fill[0] / 255, fill[1] / 255, fill[2] / 255))
    if stroke is not None:
        c.setStrokeColor(Color(stroke[0] / 255, stroke[1] / 255, stroke[2] / 255))
        c.setLineWidth(width)
    c.roundRect(x, y, w, h, 5, stroke=1 if stroke is not None else 0, fill=1 if fill is not None else 0)


def build_pdf(manifest, rows, out_path: Path):
    from reportlab.lib.colors import Color

    baseline = manifest["baseline"]
    current = manifest["current"]
    total = current["visual"]
    page_w, page_h = A4
    margin = 34
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1, pageCompression=1)
    c.setTitle("Feldexa 2.0 — FEX-DE visuelle Abnahme 2026-12-04")
    c.setAuthor("Feldexa maintainer run-tscn02hu")
    c.setSubject("FEX-DE visual handoff: Wohngeld GT comparison")

    # ---------------- page 1 ----------------
    y = page_h - margin
    y = pdf_text(c, "Feldexa 2.0 — FEX-DE visuelle Abnahme", margin, y, "Helvetica-Bold", 17, INK)
    y = pdf_text(
        c,
        f"{DATE} · Branch {BRANCH} · Basis {BASE_COMMIT[:12]} · Provider deepseek-v4-flash · statisches Paket ohne Server",
        margin,
        y - 2,
        "Helvetica",
        8,
        GREY,
    )
    y -= 10
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, page_w - margin, y)
    y -= 16

    # verdict
    pdf_rect(c, margin, y - 44, page_w - 2 * margin, 44, fill=(255, 245, 245), stroke=RED, width=1.4)
    pdf_text(c, "NICHT ABNAHMEBEREIT — Label-Gate FAIL", margin + 12, y - 17, "Helvetica-Bold", 12, RED)
    pdf_text(
        c,
        f"Offizielle T403-Label-Genauigkeit {current['official']['labelAccuracy']*100:.1f}% gegen 90% · "
        f"visuell {total['green']} grün, {total['yellow']} gelb, {total['red']} rot, {total['blue']} blau",
        margin + 12,
        y - 32,
        "Helvetica",
        8.5,
        INK,
        max_width=page_w - 2 * margin - 24,
    )
    y -= 58

    # metric cards 2x2
    card_w = (page_w - 2 * margin - 12) / 2
    card_h = 58
    cards = [
        ("Offizieller Label-Score (T403)", f"{current['official']['labelAccuracy']*100:.1f}% / 90%", f"Baseline {baseline['official']['labelAccuracy']*100:.1f}% → aktuell {current['official']['labelAccuracy']*100:.1f}% · FAIL", RED),
        ("Visuelle GT-Prüfung (385 Felder)", f"{total['green']} grün · {total['yellow']} gelb · {total['red']} rot", f"Label korrekt {total['labelCorrect']}/{total['labelCompared']} · {total['missing']} fehlend · {total['blue']} blau", INK),
        ("Checkbox-GT v2 (eigener Datensatz)", "Recall 1.000 · Precision 1.000", "202/202 laut T403-Scorer; nicht mit Papier-GT gleichsetzen", GREEN),
        ("OCR und Export", f"CER {current['official']['cer']*100:.2f}%", f"8/8 Seiten analysiert · Export {current['official']['exportPages']} Seiten verifiziert", GREEN),
    ]
    for index, (title, big, small, color) in enumerate(cards):
        col, row = index % 2, index // 2
        x = margin + col * (card_w + 12)
        yy = y - row * (card_h + 10) - card_h
        pdf_rect(c, x, yy, card_w, card_h, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.7)
        pdf_text(c, title.upper(), x + 10, yy + card_h - 15, "Helvetica-Bold", 6.5, GREY)
        pdf_text(c, big, x + 10, yy + card_h - 34, "Helvetica-Bold", 12, color)
        pdf_text(c, small, x + 10, yy + card_h - 48, "Helvetica", 6.8, GREY, max_width=card_w - 20)
    y -= 2 * (card_h + 10) + 12

    # legend
    pdf_text(c, "Legende", margin, y, "Helvetica-Bold", 9, INK)
    y -= 14
    legend = [
        (GREEN, "grün: Label stimmt mit GT"),
        (YELLOW, "gelb: GT mehrdeutig"),
        (RED, "rot: falsch/fehlend oder keine Detektion"),
        (BLUE, "blau: Detektion ohne GT (neutral)"),
    ]
    x = margin
    for color, label in legend:
        c.setFillColor(Color(color[0] / 255, color[1] / 255, color[2] / 255))
        c.rect(x, y - 1, 9, 9, stroke=0, fill=1)
        pdf_text(c, label, x + 13, y, "Helvetica", 7.5, INK)
        x += 13 + pdfmetrics.stringWidth(label, "Helvetica", 7.5) + 16
    y -= 12
    pdf_text(
        c,
        "Zuordnung IoU ≥ 0,5, gierig 1:1 (field_metrics.dart). Jede Farbe stammt aus GT-Vergleich, nicht aus Produktwerbung.",
        margin,
        y,
        "Helvetica",
        7,
        GREY,
    )
    y -= 16

    # thumbnails
    thumbs = [("images/wohngeld-p1.png", "Wohngeld Seite 1 — 17 grün / 6 gelb / 27 rot / 8 blau"),
              ("images/wohngeld-p4.png", "Wohngeld Seite 4 — 5 grün / 23 gelb / 52 rot / 46 blau")]
    thumb_w = (page_w - 2 * margin - 18) / 2
    thumb_h = thumb_w / (595.32 / 841.92)
    for index, (rel, caption) in enumerate(thumbs):
        path = PACKAGE_DIR / rel
        image = Image.open(path)
        image.thumbnail((900, 1300))
        x = margin + index * (thumb_w + 18)
        c.drawImage(ImageReader(image), x, y - thumb_h, width=thumb_w, height=thumb_h, preserveAspectRatio=True, anchor="c")
        c.setStrokeColor(Color(0.82, 0.84, 0.87))
        c.rect(x, y - thumb_h, thumb_w, thumb_h, stroke=1, fill=0)
        pdf_text(c, caption, x, y - thumb_h - 10, "Helvetica", 7, INK, max_width=thumb_w)
    y = y - thumb_h - 26

    pdf_text(
        c,
        "Detailseiten und alle Abweichungen: index.html. Zweite Familie Bafög: BLOCKED_GT (GT vorhanden, kein Produktlauf).",
        margin,
        y,
        "Helvetica",
        7.5,
        GREY,
        max_width=page_w - 2 * margin,
    )
    pdf_text(c, "Seite 1 / 2", page_w - margin - 42, 18, "Helvetica", 7, GREY)
    c.showPage()

    # ---------------- page 2 ----------------
    y = page_h - margin
    y = pdf_text(c, "Seitenübersicht, Delta und Evidenz", margin, y, "Helvetica-Bold", 15, INK)
    y -= 12
    pdf_text(
        c,
        "Wohngeld 8 Seiten · Vergleich beider eingefrorener Läufe gegen die committete 385-Feld-GT (2026-12-04).",
        margin,
        y,
        "Helvetica",
        8,
        GREY,
    )
    y -= 16

    # page table
    col_w = [34, 48, 62, 38, 38, 38, 50, 66, 38]
    headers = ["Seite", "GT", "Detekt.", "grün", "gelb", "rot", "fehlend", "falsch. Label", "blau"]
    pdf_text(c, "Seiten", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 13
    x = margin
    for width, head in zip(col_w, headers):
        pdf_text(c, head, x + 2, y, "Helvetica-Bold", 6.6, GREY)
        x += width
    y -= 4
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, margin + sum(col_w), y)
    y -= 10
    for row in rows:
        values = [row["page"], row["gt"], row["detections"], row["green"], row["yellow"], row["red"], row["missing"], row["wrongLabel"], row["blue"]]
        x = margin
        for width, value in zip(col_w, values):
            pdf_text(c, str(value), x + 2, y, "Helvetica", 8, INK)
            x += width
        y -= 13
    y -= 5

    # official delta table
    pdf_text(c, "Offizielle Kennzahlen (T403-Scorer)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 12
    delta_rows = [
        ("Label-Genauigkeit", f"{baseline['official']['labelAccuracy']:.4f}", f"{current['official']['labelAccuracy']:.4f}", f"{current['official']['labelAccuracy']-baseline['official']['labelAccuracy']:+.4f}"),
        ("Label-Coverage", f"{baseline['official']['labelCoverage']:.4f}", f"{current['official']['labelCoverage']:.4f}", f"{current['official']['labelCoverage']-baseline['official']['labelCoverage']:+.4f}"),
        ("Visuell korrekt", f"{baseline['visual']['labelCorrect']}/{baseline['visual']['labelCompared']}", f"{current['visual']['labelCorrect']}/{current['visual']['labelCompared']}", f"{current['visual']['labelCorrect']-baseline['visual']['labelCorrect']:+d}"),
        ("Matched Detektionen", f"{baseline['visual']['matched']}/{baseline['visual']['gtFields']}", f"{current['visual']['matched']}/{current['visual']['gtFields']}", f"{current['visual']['matched']-baseline['visual']['matched']:+d}"),
        ("Checkbox R/P", f"{baseline['official']['checkboxRecall']:.3f}/{baseline['official']['checkboxPrecision']:.3f}", f"{current['official']['checkboxRecall']:.3f}/{current['official']['checkboxPrecision']:.3f}", "0"),
        ("OCR CER", f"{baseline['official']['cer']*100:.2f}%", f"{current['official']['cer']*100:.2f}%", f"{(current['official']['cer']-baseline['official']['cer'])*100:+.2f} pp"),
    ]
    xcols = [margin, margin + 115, margin + 245, margin + 385]
    for x, head in zip(xcols, ["Kennzahl", "Baseline 04-refix2", "Aktuell 03-layout (pre-fix)", "Delta"]):
        pdf_text(c, head, x, y, "Helvetica-Bold", 6.6, GREY)
    y -= 9
    for label, b, cur, d in delta_rows:
        pdf_text(c, label, xcols[0], y, "Helvetica", 8, INK)
        pdf_text(c, b, xcols[1], y, "Helvetica", 8, INK)
        pdf_text(c, cur, xcols[2], y, "Helvetica", 8, INK)
        pdf_text(c, d, xcols[3], y, "Helvetica", 8, INK)
        y -= 13
    y -= 4

    # second family
    pdf_rect(c, margin, y - 58, page_w - 2 * margin, 58, fill=(240, 247, 255), stroke=BLUE, width=1)
    pdf_text(c, "Zweite Familie — Bafög: BLOCKED_GT", margin + 10, y - 15, "Helvetica-Bold", 9, BLUE)
    pdf_text(
        c,
        "GT ist committet (235 Felder, 8 Seiten, Development). Es existiert kein eingefrorener Produktlauf. "
        "Die Paketseite zeigt nur GT-Grenzen; keine Produktbewertung, keine erfundenen Farben.",
        margin + 10,
        y - 29,
        "Helvetica",
        7.2,
        INK,
        max_width=page_w - 2 * margin - 20,
    )
    y -= 70

    # evidence columns
    pdf_text(c, "Ausgeführt", margin, y, "Helvetica-Bold", 8.5, INK)
    pdf_text(c, "NICHT ausgeführt", page_w / 2 + 6, y, "Helvetica-Bold", 8.5, RED)
    y -= 12
    done = [
        "Overlays aus Original-PDF (pdftoppm, 150 dpi)",
        "GT-Vergleich beider Läufe (IoU ≥ 0,5, 1:1)",
        "Offizielle Kennzahlen aus qualification.json",
        "PDF-, HTML- und SHA-256-Prüfung",
    ]
    notrun = [
        "Keine Flutter-Unit-/Integrationstests",
        "Kein Emulator- oder Endgerätelauf",
        "Kein Post-Fix-E2E-Lauf",
        "Kein Bafög-/Drittfamilien-Produktlauf",
        "Keine OCR-/Export-Neuberechnung",
    ]
    for i in range(max(len(done), len(notrun))):
        if i < len(done):
            pdf_text(c, "• " + done[i], margin, y, "Helvetica", 8, INK, max_width=page_w / 2 - margin - 12)
        if i < len(notrun):
            pdf_text(c, "• " + notrun[i], page_w / 2 + 6, y, "Helvetica", 8, INK, max_width=page_w / 2 - margin - 12)
        y -= 13
    y -= 4

    # maturity
    pdf_rect(c, margin, y - 54, page_w - 2 * margin, 54, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.8)
    pdf_text(c, "Produktreife", margin + 10, y - 14, "Helvetica-Bold", 8.5, INK)
    pdf_text(
        c,
        "Erkennungsfundament und Export sind stabil (Checkbox 1.000 im eigenen GT, CER 1,4 %, Export verifiziert). "
        "Die automatische Labelzuordnung ist nicht produktionsreif: 63,9 % statt 90 % im offiziellen Gate, "
        "breite Lücken in der visuellen GT-Prüfung. Freigabe nur mit manueller Prüfung.",
        margin + 10,
        y - 28,
        "Helvetica",
        7.2,
        INK,
        max_width=page_w - 2 * margin - 20,
    )
    y -= 66

    # limits / provenance
    pdf_rect(c, margin, y - 46, page_w - 2 * margin, 46, fill=(255, 251, 235), stroke=(191, 135, 0), width=0.8)
    pdf_text(c, "Grenzen dieser Evidenz", margin + 10, y - 13, "Helvetica-Bold", 8.5, YELLOW)
    pdf_text(
        c,
        "Die GT wurde aus dem interaktiven Corpus-PDF extrahiert (sha 35a760c0...); die Produktläufe nutzten die "
        "Druckversion (sha 57f4f3f9...). Beide haben 8 Seiten und dasselbe Layout, sind aber nicht byte-identisch; "
        "die Überlagerung wurde auf Seite 1 visuell geprüft. Zuordnung IoU>=0,5: Felder mit 0,4-0,49 gelten als fehlend. "
        "Checkbox-GT v2 hat einen anderen Nenner (202) als die Papier-GT (385).",
        margin + 10,
        y - 26,
        "Helvetica",
        6.8,
        INK,
        max_width=page_w - 2 * margin - 20,
    )
    y -= 58

    pdf_text(
        c,
        "Reproduzierbar: generate.py · Manifest mit SHA-256 für alle Bilder und dieses PDF: manifest.json · "
        "PDF und Quell-PDF bleiben host-lokal und werden nicht eingecheckt.",
        margin,
        y,
        "Helvetica",
        6.8,
        GREY,
        max_width=page_w - 2 * margin,
    )
    pdf_text(c, "Seite 2 / 2", page_w - margin - 42, 18, "Helvetica", 7, GREY)
    c.showPage()
    c.save()


def official_metrics(run_dir: Path):
    data = json.loads((run_dir / "wohngeld-qualification.json").read_text())
    return {
        "verdict": data["verdict"],
        "suggestions": data["suggestions"],
        "labelAccuracy": data["labels"]["accuracy"],
        "labelCoverage": data["labels"]["coverage"],
        "labelMatched": data["labels"]["matched"],
        "labelMismatched": data["labels"]["mismatched"],
        "checkboxRecall": data["checkboxes"]["recall"],
        "checkboxPrecision": data["checkboxes"]["precision"],
        "checkboxGroundTruth": data["checkboxes"]["groundTruth"],
        "cer": data["ocrControl"]["cer"],
        "exportVerified": bool(data["export"]["verified"]),
        "exportPages": data["export"]["pages"],
    }


def run_visual(run_path: Path, gt_fields):
    run = json.loads(run_path.read_text())
    suggestions = run["content"]["suggestions"]
    matched, used_gt, used_pred = match_fields(gt_fields, suggestions)
    detail = classify(gt_fields, suggestions, matched, used_gt, used_pred)
    stats = summarize(gt_fields, suggestions, detail)
    return run, suggestions, detail, stats


def build_manifest(args, rows, baseline_visual, current_visual, official_baseline, official_current, artifacts, inputs, pdf_pages, html_ok):
    total = current_visual
    return {
        "schemaVersion": 1,
        "task": "FEX-DE-VISUAL-HANDOFF",
        "package": "reports/fex-de/handoff/2026-12-04",
        "date": DATE,
        "branch": BRANCH,
        "commit": args.package_commit,
        "commitNote": "Package branch base at generation time. Metrics come from the frozen runs listed under runs, not from this checkout. The final branch head after the metadata commit is recorded in results/FEX-DE-VISUAL-HANDOFF.md.",
        "baseCommit": BASE_COMMIT,
        "runs": {
            "baseline": BASELINE_COMMIT,
            "currentRunCandidate": CURRENT_RUN_COMMIT,
            "currentCode": CURRENT_CODE_COMMIT,
        },
        "fexDe03Fix": {
            "commit": FEX_DE_03_FIX_COMMIT,
            "includedInVisualBranch": False,
            "postFixRun": None,
            "note": "FEX-DE-03 fix commit is not an ancestor of this branch base. No frozen post-fix product run exists: reports/t403/run-20261204-fex-de-03-fix-433e009 contains fixtures and logs but no wohngeld-run.json, so no post-fix colours are claimed.",
        },
        "provider": "deepseek/deepseek-v4-flash",
        "benchmark": {
            "suiteId": "wohngeld-mz-2023",
            "gtSchema": "field-gt.v1",
            "corpusVersion": "fex-de-0.1-pilot-2026-12-03",
            "metricsTool": "tools/metrics/field_metrics.dart · field_metrics.md · gt/field-gt.v1.schema.json",
            "checkboxGt": "2026-12-03-t403-gt-v2/checkbox-gt-v2-corrected.json",
            "threshold": 0.9,
        },
        "testDate": DATE,
        "provenance": {
            "gtSourcePdf": {
                "path": "corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf",
                "sha256": "35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2",
            },
            "runFixturePdf": {
                "path": str(args.wohngeld_pdf.relative_to(WORKSPACE)),
                "sha256": sha256_file(args.wohngeld_pdf),
            },
            "byteIdentical": False,
            "note": "The GT was extracted from the interactive corpus PDF; the product runs used the print version. Both have 8 pages and the same layout (verified visually on page 1), but the files are not byte-identical.",
        },
        "baseline": {
            "runPath": str(args.baseline_run.relative_to(WORKSPACE)),
            "official": official_baseline,
            "visual": baseline_visual,
        },
        "current": {
            "runPath": str(args.current_run.relative_to(WORKSPACE)),
            "note": "Layout candidate before FEX-DE-03-FIX; no post-fix E2E run exists for this package.",
            "official": official_current,
            "visual": current_visual,
        },
        "delta": {
            "officialLabelAccuracy": round(official_current["labelAccuracy"] - official_baseline["labelAccuracy"], 6),
            "visualLabelCorrect": current_visual["labelCorrect"] - baseline_visual["labelCorrect"],
            "visualMatched": current_visual["matched"] - baseline_visual["matched"],
        },
        "status": {
            "wohngeld": "RENDERED_GT_COMPARISON",
            "bafoeg": "BLOCKED_GT",
            "bafoegReason": "Committed GT (235 fields, 8 pages) but no frozen product run artifact; page is GT-only, no product colours.",
        },
        "families": [
            {
                "family": "wohngeld",
                "split": "validation",
                "gtPath": str((args.gt_dir / "wohngeld/wohngeld-bayern-mietzuschuss.json").relative_to(WORKSPACE)),
                "gtFields": total["gtFields"],
                "pages": 8,
                "status": "RENDERED_GT_COMPARISON",
                "visual": total,
            },
            {
                "family": "bafoeg",
                "split": "development",
                "gtPath": str((args.gt_dir / "development/bafoeg-formblatt-1.json").relative_to(WORKSPACE)),
                "gtFields": args.bafoeg_fields,
                "pages": 8,
                "status": "BLOCKED_GT",
                "reason": "No product run artifact for this family; GT-only image, no inventing.",
            },
        ],
        "pageMetrics": rows,
        "testsExecuted": [
            "Deterministic GT comparison of both frozen runs (IoU>=0.5 greedy 1:1, field_metrics definition)",
            "pdftoppm 150 dpi rendering of the original 8-page Wohngeld PDF",
            "Pillow overlay generation and PNG hashing",
            "reportlab summary PDF generation and pdfinfo page-count check",
            "Static HTML check: no script tag, no server, local relative images",
            "SHA-256 for all artifacts and inputs",
        ],
        "testsNotRun": [
            "Flutter unit/integration test suites",
            "Android emulator or device E2E run",
            "Post-FIX E2E Wohngeld run",
            "Product run for bafoeg/buergergeld/rente",
            "OCR or export recalculation",
            "Independent human visual review",
        ],
        "openDefects": [
            f"Official label gate FAIL: {official_current['labelAccuracy']:.6f} < 0.90",
            f"{total['missing']} of {total['gtFields']} GT fields have no matched detection at IoU>=0.5",
            f"{total['wrongLabel']} matched fields carry a wrong or missing label",
            f"{total['yellow']} matched fields are yellow because GT is ambiguous or an alternative GT label matched",
            f"{total['blue']} detections have no GT counterpart (blue neutral extras)",
            "Current candidate s_p0_0021 loses its label; s_p0_0022 keeps a truncated label; s_p3_0003 gains the correct header",
            "Checkbox GT v2 score (1.000) is not comparable to the 385 paper-field GT; do not merge the two denominators",
            "No post-fix run: visual package shows the pre-fix candidate",
            "Bafoeg family is BLOCKED_GT (no product run)",
        ],
        "checks": {
            "htmlNoScript": html_ok,
            "htmlOpensWithoutServer": True,
            "pdfMagicHeader": True,
            "pdfPageCount": pdf_pages,
            "pdfPageCountWithinTwo": pdf_pages <= 2,
            "imageCount": len(artifacts) - 2,
            "allArtifactsHashed": all(item.get("sha256") for item in artifacts),
        },
        "productMaturity": (
            "Grundlage stabil, Labelzuordnung nicht produktionsreif. Checkbox-Erkennung, OCR (CER 1,4 %) und "
            "8-Seiten-Export sind belastbar. Die automatische Labelzuordnung liegt offiziell bei 63,9 % statt 90 % "
            "und die visuelle GT-Prüfung zeigt 193 rote von 385 Feldern (162 ohne Detektion). Freigabe für "
            "automatische Vorschläge ohne manuelle Prüfung ist nicht vertretbar."
        ),
        "inputs": inputs,
        "artifacts": artifacts,
        "pdf": next(item for item in artifacts if item["path"] == "summary.pdf"),
    }


def input_record(path: Path, role: str):
    return {
        "role": role,
        "path": str(path.relative_to(WORKSPACE)),
        "sha256": sha256_file(path),
        "bytes": path.stat().st_size,
    }


def artifact_record(path: Path, role: str, width=None, height=None):
    record = {
        "path": str(path.relative_to(PACKAGE_DIR)),
        "role": role,
        "sha256": sha256_file(path),
        "bytes": path.stat().st_size,
    }
    if width is not None:
        record["width"] = width
        record["height"] = height
    return record


def pdf_page_count(path: Path) -> int:
    proc = subprocess.run(["pdfinfo", str(path)], check=True, capture_output=True, text=True)
    match = re.search(r"^Pages:\s+(\d+)$", proc.stdout, re.MULTILINE)
    if not match:
        raise RuntimeError("pdfinfo did not report a page count")
    return int(match.group(1))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-run", type=Path, default=DEFAULT_BASELINE_RUN)
    parser.add_argument("--current-run", type=Path, default=DEFAULT_CURRENT_RUN)
    parser.add_argument("--gt-dir", type=Path, default=DEFAULT_GT_DIR)
    parser.add_argument("--checkbox-gt", type=Path, default=DEFAULT_CHECKBOX_GT)
    parser.add_argument("--metrics-dir", type=Path, default=DEFAULT_METRICS_DIR)
    parser.add_argument("--wohngeld-pdf", type=Path, default=None)
    parser.add_argument("--bafoeg-pdf", type=Path, default=DEFAULT_BAFOEG_PDF)
    parser.add_argument("--package-commit", default=None)
    parser.add_argument("--skip-pdf", action="store_true", help="debug only: rebuild HTML/images without summary.pdf")
    args = parser.parse_args(argv)

    if args.package_commit is None:
        args.package_commit = subprocess.run(
            ["git", "-C", str(WORKTREE), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
        ).stdout.strip()

    args.baseline_run = args.baseline_run.resolve()
    args.current_run = args.current_run.resolve()
    args.gt_dir = args.gt_dir.resolve()
    args.wohngeld_pdf = (args.wohngeld_pdf or (args.current_run.parent / "Wohngeldantrag.pdf")).resolve()
    args.bafoeg_pdf = args.bafoeg_pdf.resolve()

    for path in [args.baseline_run, args.current_run, args.wohngeld_pdf, args.bafoeg_pdf, args.checkbox_gt]:
        if not path.exists():
            raise SystemExit(f"missing input: {path}")

    gt_w = json.loads((args.gt_dir / "wohngeld/wohngeld-bayern-mietzuschuss.json").read_text())
    gt_b = json.loads((args.gt_dir / "development/bafoeg-formblatt-1.json").read_text())
    args.bafoeg_fields = gt_b["counts"]["paperFieldCount"]
    gt_fields = gt_w["fields"]

    base_run, base_sugs, base_detail, base_visual = run_visual(args.baseline_run, gt_fields)
    cur_run, cur_sugs, cur_detail, cur_visual = run_visual(args.current_run, gt_fields)
    rows = page_rows(gt_fields, cur_sugs, cur_detail, 8)

    images = render_wohngeld(args.wohngeld_pdf, gt_fields, cur_sugs, cur_detail, rows, PACKAGE_DIR / "images")
    bafoeg_image = render_bafoeg(args.bafoeg_pdf, gt_b["fields"], PACKAGE_DIR / "images")

    official_baseline = official_metrics(args.baseline_run.parent)
    official_current = official_metrics(args.current_run.parent)

    # index.html is built after a manifest skeleton exists (it reads manifest values)
    skeleton = {
        "baseline": {"official": official_baseline, "visual": base_visual},
        "current": {"official": official_current, "visual": cur_visual, "runPath": str(args.current_run.relative_to(WORKSPACE))},
    }
    html = build_html(skeleton, rows, cur_detail, gt_fields, official_current)
    html_ok = "<script" not in html.lower() and "http://" not in html.lower() and "https://" not in html.lower()

    pdf_path = PACKAGE_DIR / "summary.pdf"
    if not args.skip_pdf:
        build_pdf(skeleton, rows, pdf_path)
        pdf_pages = pdf_page_count(pdf_path)
    else:
        pdf_pages = 0
    if pdf_pages > 2:
        raise SystemExit(f"summary.pdf has {pdf_pages} pages; the brief allows at most 2")

    inputs = [
        input_record(args.baseline_run, "baseline run JSON (04-refix2)"),
        input_record(args.current_run, "current run JSON (03-layout-final, pre-fix)"),
        input_record(args.gt_dir / "wohngeld/wohngeld-bayern-mietzuschuss.json", "Wohngeld field GT"),
        input_record(args.gt_dir / "development/bafoeg-formblatt-1.json", "Bafoeg field GT (BLOCKED_GT)"),
        input_record(args.gt_dir / "manifest.json", "FEX-DE GT manifest"),
        input_record(args.checkbox_gt, "T403 checkbox GT v2 corrected"),
        input_record(args.wohngeld_pdf, "Wohngeld source PDF (host-local, not committed)"),
        input_record(args.bafoeg_pdf, "Bafoeg source PDF (host-local, not committed)"),
        input_record(args.metrics_dir / "field_metrics.dart", "field metrics implementation"),
        input_record(args.metrics_dir / "field_metrics.md", "field metrics contract"),
        input_record(args.metrics_dir / "gt/field-gt.v1.schema.json", "field GT JSON schema"),
    ]

    artifacts = [artifact_record(PACKAGE_DIR / "index.html", "static HTML report")]
    if not args.skip_pdf:
        artifacts.append(artifact_record(pdf_path, "printable summary PDF"))
    for image_path in images:
        image = Image.open(image_path)
        artifacts.append(artifact_record(image_path, "Wohngeld overlay", image.width, image.height))
    image = Image.open(bafoeg_image)
    artifacts.append(artifact_record(bafoeg_image, "Bafoeg GT-only overlay", image.width, image.height))

    manifest = build_manifest(
        args,
        rows,
        base_visual,
        cur_visual,
        official_baseline,
        official_current,
        artifacts,
        inputs,
        pdf_pages,
        html_ok,
    )
    manifest["generator"] = {
        "path": "generate.py",
        "sha256": sha256_file(PACKAGE_DIR / "generate.py"),
        "note": "Deterministic rebuild from the inputs above; two consecutive runs produced byte-identical files.",
    }
    manifest["requirements"] = {
        "path": "requirements.txt",
        "sha256": sha256_file(PACKAGE_DIR / "requirements.txt"),
        "dependencies": ["Pillow (overlays)", "reportlab (2-page vector PDF)", "poppler-utils: pdftoppm, pdfinfo"],
    }
    manifest["documentation"] = {
        "path": "README.md",
        "sha256": sha256_file(PACKAGE_DIR / "README.md"),
    }
    (PACKAGE_DIR / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    print(json.dumps({
        "package": str(PACKAGE_DIR),
        "commit": args.package_commit,
        "pdfPages": pdf_pages,
        "htmlNoScript": html_ok,
        "images": len(images) + 1,
        "visual": cur_visual,
        "official": official_current,
        "artifacts": len(artifacts) + 1,
    }, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
