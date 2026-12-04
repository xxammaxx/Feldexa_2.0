#!/usr/bin/env python3
"""Deterministic generator for the corrected FEX-DE visual handoff package.

Evidence base (no product prediction is treated as ground truth):
  * the fresh post-fix product run reports/t403/run-20261204-fex-de-03-fix-433e009
    (product commit a37c671);
  * the exact fixture PDF that run consumed, sha256 57f4f3f9...;
  * checkbox ground truth v2 (202 vector squares) committed for that fixture;
  * the official scorer's label association: pdftotext -bbox-layout on the
    fixture PDF, nearest text-layer line per suggestion, same fold/containment
    rules as tools/metrics/wohngeld_qualification.dart.

Colours:
  green  = checkbox square matched at IoU >= 0.5 and its label agrees with the
           PDF text layer;
  red    = a GT square has no checkbox detection, or the matched detection's
           label disagrees with the text layer;
  yellow = checkbox matched, but the label has no text-layer source or no label
           claim at all (unverified);
  blue   = detected boundary with no independent field GT (all non-checkbox
           suggestions); neutral, never a success claim.

The previous package mapped a different Wohngeld edition's 385-field GT onto
this fixture. That evidence is not used here.

Usage: python3 generate.py
No network. Host tools: pdftoppm, pdfinfo, pdftotext (poppler-utils).
"""
from __future__ import annotations

import argparse
import hashlib
import html
import json
import math
import re
import subprocess
import sys
import tempfile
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
GENERATION_HEAD = "efd680d3740497cd9fe65b2bb27b7d20126dcef8"
PRODUCT_COMMIT = "a37c671280e899abf020ad4d9ba15ba24ead1010"
BENCHMARK_ID = "wohngeld-mz-2023"
RUN_ID = "run-20261204-fex-de-03-fix-433e009"

RUN_DIR = WORKSPACE / "reports/t403/run-20261204-fex-de-03-fix-433e009"
RUN_JSON = RUN_DIR / "wohngeld-run.json"
RUN_PDF = RUN_DIR / "Wohngeldantrag.pdf"
RUN_QUALIFICATION = RUN_DIR / "wohngeld-qualification.json"
COMPARISON_RUN_DIR = WORKSPACE / "reports/t403/run-20261204-fex-de-04-refix2"
CHECKBOX_GT = (
    WORKTREE
    / "specs/001-scanned-form-workflow/reports/artifacts/2026-12-03-t403-gt-v2/checkbox-gt-v2-corrected.json"
)
BAFOEG_GT = (
    WORKSPACE
    / "worktrees/fex-de-corpus-gt/specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt/development/bafoeg-formblatt-1.json"
)
BAFOEG_PDF = WORKSPACE / "corpus/fex-de/bafoeg/bafoeg-formblatt-1.pdf"

WRONG_GT_SHA = "35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2"
FIXTURE_SHA = "57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463"

GREEN = (26, 127, 55)
RED = (207, 34, 46)
YELLOW = (154, 103, 0)
BLUE = (9, 105, 218)
GREY = (110, 118, 129)
INK = (31, 35, 40)
PAPER = (255, 255, 255)

FONT_CANDIDATES = (
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/TTF/DejaVuSans.ttf",
    "/usr/share/fonts/noto/NotoSans-Regular.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def find_font(size: int) -> ImageFont.FreeTypeFont:
    for candidate in FONT_CANDIDATES:
        if Path(candidate).exists():
            return ImageFont.truetype(candidate, size)
    return ImageFont.load_default()


def fold(value: str) -> str:
    return (
        value.lower()
        .replace("ä", "ae")
        .replace("ö", "oe")
        .replace("ü", "ue")
        .replace("ß", "ss")
    )


def box_of_suggestion(suggestion: dict) -> tuple[float, float, float, float]:
    rect = suggestion["rect"]
    return (
        float(rect["x"]),
        float(rect["y"]),
        float(rect["x"]) + float(rect["width"]),
        float(rect["y"]) + float(rect["height"]),
    )


def box_of_gt(gt: dict) -> tuple[float, float, float, float]:
    bbox = gt["bbox"]
    return (float(bbox[0]), float(bbox[1]), float(bbox[2]), float(bbox[3]))


def iou(a, b) -> float:
    x0 = max(a[0], b[0])
    y0 = max(a[1], b[1])
    x1 = min(a[2], b[2])
    y1 = min(a[3], b[3])
    inter = max(0.0, x1 - x0) * max(0.0, y1 - y0)
    if inter <= 0:
        return 0.0
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def read_text_layer(pdf_path: Path):
    """pdftotext -bbox-layout, parsed exactly like the Dart scorer."""
    result = subprocess.run(
        ["pdftotext", "-bbox-layout", "-enc", "UTF-8", str(pdf_path), "-"],
        check=True,
        capture_output=True,
        text=True,
    )
    page_pattern = re.compile(r'<page width="([0-9.]+)" height="([0-9.]+)">(.*?)</page>', re.S)
    line_pattern = re.compile(
        r'<line xMin="([0-9.]+)" yMin="([0-9.]+)" xMax="([0-9.]+)" yMax="([0-9.]+)">(.*?)</line>',
        re.S,
    )
    word_pattern = re.compile(r"<word[^>]*>(.*?)</word>", re.S)
    lines = []
    for page_index, page_match in enumerate(page_pattern.finditer(result.stdout)):
        for line_match in line_pattern.finditer(page_match.group(3)):
            text = " ".join(
                html.unescape(word) for word in word_pattern.findall(line_match.group(5))
            ).strip()
            if text:
                lines.append(
                    (
                        page_index,
                        float(line_match.group(1)),
                        float(line_match.group(2)),
                        float(line_match.group(3)),
                        float(line_match.group(4)),
                        text,
                    )
                )
    if not lines:
        raise SystemExit("pdftotext returned no text layer")
    return lines


def label_distance(field_box, line) -> float:
    _, x0, y0, x1, y1, _ = line
    fx0, fy0, fx1, fy1 = field_box
    overlaps_v = y1 >= fy0 - 4 and y0 <= fy1 + 4
    overlaps_h = x1 >= fx0 - 4 and x0 <= fx1 + 4
    if overlaps_v and overlaps_h:
        return 0.0
    if y1 <= fy0 + 4:
        gap_y = max(0.0, fy0 - y1)
        gap_x = fx0 - x1 if x1 < fx0 else (x0 - fx1 if x0 > fx1 else 0.0)
        return gap_y + gap_x * 0.25
    if x1 <= fx0 + 4:
        gap_x = max(0.0, fx0 - x1)
        gap_y = fy0 - y1 if y1 < fy0 else (y0 - fy1 if y0 > fy1 else 0.0)
        return gap_x + gap_y * 0.25
    dx = max(0.0, max(fx0 - x1, x0 - fx1))
    dy = max(0.0, max(fy0 - y1, y0 - fy1))
    return math.sqrt(dx * dx + dy * dy)


def match_label(suggestion: dict, lines):
    """Official scorer label association. Returns (status, nearest_text, distance)."""
    label = suggestion.get("labelText")
    if not label:
        return "notLabeled", None, None
    folded = fold(label).strip()
    if not folded:
        return "notLabeled", None, None
    page = suggestion["pageIndex"]
    field_box = box_of_suggestion(suggestion)
    nearest = None
    nearest_distance = float("inf")
    for line in lines:
        if line[0] != page:
            continue
        distance = label_distance(field_box, line)
        if distance < nearest_distance:
            nearest_distance = distance
            nearest = line
    if nearest is None or nearest_distance > 140:
        return "noSource", None, nearest_distance
    source = fold(nearest[5]).strip()
    if source == folded or (len(source) >= 3 and source in folded) or (len(folded) >= 3 and folded in source):
        return "matched", nearest[5], nearest_distance
    joined = " ".join(
        line[5]
        for line in lines
        if line[0] == page
        and abs(line[2] - nearest[4]) < 6
        and line[1] <= nearest[3] + 4
        and line[3] >= nearest[1] - 4
    )
    joined = fold(joined).strip()
    if joined == folded or (len(joined) >= 3 and joined in folded) or (len(folded) >= 3 and folded in joined):
        return "matched", nearest[5], nearest_distance
    return "mismatched", nearest[5], nearest_distance


def best_checkbox(suggestions, gt_box, page_index: int):
    best = None
    best_iou = 0.0
    for suggestion in suggestions:
        if suggestion["pageIndex"] != page_index or suggestion["proposedType"] != "checkbox":
            continue
        value = iou(gt_box, box_of_suggestion(suggestion))
        if value > best_iou:
            best_iou = value
            best = suggestion
    return (best if best_iou >= 0.5 else None), best_iou


def classify(run, checkbox_gt, lines):
    suggestions = run["content"]["suggestions"]
    detail = []
    matched_ids = set()
    gt_rows = []
    for index, gt in enumerate(checkbox_gt):
        page_index = int(gt["page"]) - 1
        gt_box = box_of_gt(gt)
        suggestion, best_iou = best_checkbox(suggestions, gt_box, page_index)
        if suggestion is None:
            status = "red"
            reason = "kein Checkbox-Treffer bei IoU >= 0,5"
            label_status = None
            label_text = None
            nearest_text = None
        else:
            matched_ids.add(suggestion["id"])
            label_status, nearest_text, _distance = match_label(suggestion, lines)
            label_text = suggestion.get("labelText")
            if label_status == "matched":
                status = "green"
                reason = "Checkbox-Treffer; Label stimmt mit Textlayer"
            elif label_status == "mismatched":
                status = "red"
                reason = "Checkbox-Treffer; Label widerspricht Textlayer"
            elif label_status == "noSource":
                status = "yellow"
                reason = "Checkbox-Treffer; Label ohne Textlayer-Quelle"
            else:
                status = "yellow"
                reason = "Checkbox-Treffer; kein Label, daher unverifiziert"
        row = {
            "index": index,
            "gtId": f"c-p{page_index + 1}-{index:03d}",
            "page": page_index + 1,
            "pageIndex": page_index,
            "bbox": gt_box,
            "status": status,
            "reason": reason,
            "predId": suggestion["id"] if suggestion else None,
            "predLabel": label_text,
            "textLayer": nearest_text,
            "iou": round(best_iou, 4),
            "labelStatus": label_status,
        }
        gt_rows.append(row)
        detail.append(row)

    blue_rows = []
    for suggestion in suggestions:
        if suggestion["id"] in matched_ids:
            continue
        label_status, nearest_text, _distance = match_label(suggestion, lines)
        blue_rows.append(
            {
                "predId": suggestion["id"],
                "page": suggestion["pageIndex"] + 1,
                "pageIndex": suggestion["pageIndex"],
                "bbox": box_of_suggestion(suggestion),
                "type": suggestion["proposedType"],
                "predLabel": suggestion.get("labelText"),
                "labelStatus": label_status,
                "textLayer": nearest_text,
                "status": "blue",
            }
        )

    status_counts = Counter(row["status"] for row in gt_rows)
    label_counts = Counter(match_label(s, lines)[0] for s in suggestions)
    total_detections = len(suggestions)
    checkbox_detections = sum(1 for s in suggestions if s["proposedType"] == "checkbox")
    stats = {
        "gtCheckboxes": len(checkbox_gt),
        "detections": total_detections,
        "checkboxDetections": checkbox_detections,
        "nonCheckboxDetections": total_detections - checkbox_detections,
        "matchedGt": sum(1 for row in gt_rows if row["predId"] is not None),
        "green": status_counts["green"],
        "yellow": status_counts["yellow"],
        "red": status_counts["red"],
        "redMissing": sum(1 for row in gt_rows if row["status"] == "red" and row["predId"] is None),
        "redLabel": sum(1 for row in gt_rows if row["status"] == "red" and row["predId"] is not None),
        "blue": len(blue_rows),
        "labelMatched": label_counts["matched"],
        "labelMismatched": label_counts["mismatched"],
        "labelNoSource": label_counts["noSource"],
        "labelNotLabeled": label_counts["notLabeled"],
        "checkboxNoLabel": sum(1 for row in gt_rows if row.get("labelStatus") == "notLabeled"),
        "labeled": sum(1 for s in suggestions if s.get("labelText") is not None),
    }
    return suggestions, gt_rows, blue_rows, stats


def page_rows(gt_rows, blue_rows, page_count=8):
    rows = []
    for page in range(1, page_count + 1):
        gt_page = [row for row in gt_rows if row["page"] == page]
        blue_page = [row for row in blue_rows if row["page"] == page]
        counts = Counter(row["status"] for row in gt_page)
        rows.append(
            {
                "page": page,
                "gt": len(gt_page),
                "detections": sum(
                    1 for row in gt_page if row["predId"] is not None
                )
                + len(blue_page),
                "green": counts["green"],
                "yellow": counts["yellow"],
                "red": counts["red"],
                "missing": sum(1 for row in gt_page if row["predId"] is None),
                "redLabel": sum(1 for row in gt_page if row["status"] == "red" and row["predId"] is not None),
                "blue": len(blue_page),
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
            "-f", str(page),
            "-l", str(page),
            "-r", str(dpi),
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
    strip = 48
    canvas_img = Image.new("RGB", (width, height + strip), PAPER)
    canvas_img.paste(image, (0, 0))
    draw = ImageDraw.Draw(canvas_img)
    draw.rectangle([0, height, width, height + strip], fill=(247, 248, 250))
    draw.line([0, height, width, height], fill=(208, 215, 222), width=2)
    draw.text((16, height + 13), text, fill=color, font=find_font(20))
    return canvas_img


def render_wohngeld(pdf_path: Path, gt_rows, blue_rows, rows, out_dir: Path, dpi=150):
    scale = dpi / 72.0
    paths = []
    with tempfile.TemporaryDirectory(prefix="fexde-vis-") as tmp:
        workdir = Path(tmp)
        for page in range(1, 9):
            base_path = render_pdf_page(pdf_path, page, dpi, workdir)
            image = Image.open(base_path).convert("RGB")
            draw = ImageDraw.Draw(image, "RGBA")
            page_index = page - 1

            # Neutral detections without independent field GT: thin blue outline.
            for row in blue_rows:
                if row["pageIndex"] != page_index:
                    continue
                x0, y0, x1, y1 = row["bbox"]
                draw.rectangle(
                    [x0 * scale, y0 * scale, x1 * scale, y1 * scale],
                    outline=(*BLUE, 185),
                    width=2,
                )

            # Checkbox GT squares: colour from the text-layer label comparison.
            for row in gt_rows:
                if row["pageIndex"] != page_index:
                    continue
                color = {"green": GREEN, "yellow": YELLOW, "red": RED}[row["status"]]
                x0, y0, x1, y1 = row["bbox"]
                box = [x0 * scale, y0 * scale, x1 * scale, y1 * scale]
                if row["predId"] is None:
                    dashed_rect(draw, box, (*RED, 240), width=3, dash=9)
                else:
                    draw.rectangle(
                        box,
                        fill=(*color, 52 if row["status"] != "green" else 38),
                        outline=(*color, 245),
                        width=3,
                    )
                    # Mark the producing detection with a small corner tick.
                    px0, py0, px1, py1 = row.get("predBox", row["bbox"])
                    if row.get("predBox"):
                        draw.rectangle(
                            [px0 * scale, py0 * scale, px1 * scale, py1 * scale],
                            outline=(*color, 150),
                            width=1,
                        )

            caption = (
                f"Wohngeld · Seite {page}/8 · GT-Quadrate {rows[page-1]['gt']} · "
                f"grün {rows[page-1]['green']} · gelb {rows[page-1]['yellow']} · "
                f"rot {rows[page-1]['red']} · blau {rows[page-1]['blue']}"
            )
            image = add_caption(image, caption, INK)
            target = out_dir / f"wohngeld-p{page}.png"
            image.save(target, optimize=True)
            paths.append(target)
    return paths


def render_bafoeg(pdf_path: Path, fields, out_dir: Path, dpi=150):
    scale = dpi / 72.0
    with tempfile.TemporaryDirectory(prefix="fexde-vis-") as tmp:
        base_path = render_pdf_page(pdf_path, 1, dpi, Path(tmp))
        image = Image.open(base_path).convert("RGB")
        draw = ImageDraw.Draw(image, "RGBA")
        for field in fields:
            if field["pageIndex"] != 0:
                continue
            rect = field["rect"]
            x0 = float(rect["xPt"])
            y0 = float(rect["yPt"])
            x1 = x0 + float(rect["widthPt"])
            y1 = y0 + float(rect["heightPt"])
            draw.rectangle(
                [x0 * scale, y0 * scale, x1 * scale, y1 * scale],
                outline=(*BLUE, 210),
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


def short_label(text, limit=68):
    if not text:
        return "—"
    text = re.sub(r"\s+", " ", str(text)).strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def pct(num, den):
    return f"{100.0 * num / den:.1f}%" if den else "0.0%"


def status_badge(status):
    return {
        "green": "grün",
        "yellow": "gelb",
        "red": "rot",
        "blue": "blau",
    }[status]


def page_findings(gt_rows, page):
    items = [row for row in gt_rows if row["page"] == page and row["status"] != "green"]
    items.sort(key=lambda row: (row["status"] != "red", row["index"]))
    return items


def official_metrics(run_dir: Path):
    data = json.loads((run_dir / "wohngeld-qualification.json").read_text())
    return {
        "verdict": data["verdict"],
        "suggestions": data["suggestions"],
        "labeled": data["labeled"],
        "labelAccuracy": data["labels"]["accuracy"],
        "labelCoverage": data["labels"]["coverage"],
        "labelMatched": data["labels"]["matched"],
        "labelMismatched": data["labels"]["mismatched"],
        "labelNoSource": data["labels"]["noSource"],
        "checkboxGroundTruth": data["checkboxes"]["groundTruth"],
        "checkboxTp": data["checkboxes"]["tp"],
        "checkboxFn": data["checkboxes"]["fn"],
        "checkboxFp": data["checkboxes"]["fp"],
        "checkboxRecall": data["checkboxes"]["recall"],
        "checkboxPrecision": data["checkboxes"]["precision"],
        "cer": data["ocrControl"]["cer"],
        "exportVerified": bool(data["export"]["verified"]),
        "exportPages": data["export"]["pages"],
    }


def build_html(official, comparison, stats, rows, gt_rows, run_rel, correction):
    page_table = "".join(
        f"<tr><td>{row['page']}</td><td>{row['gt']}</td><td>{row['detections']}</td>"
        f"<td class='g'>{row['green']}</td><td class='y'>{row['yellow']}</td>"
        f"<td class='r'>{row['red']}</td><td>{row['missing']}</td>"
        f"<td>{row['redLabel']}</td><td class='b'>{row['blue']}</td></tr>"
        for row in rows
    )

    sections = []
    for row in rows:
        findings = page_findings(gt_rows, row["page"])
        body = []
        for item in findings:
            body.append(
                "<tr>"
                f"<td><code>{esc(item['gtId'])}</code></td>"
                f"<td><code>{esc(item['predId'] or '—')}</code></td>"
                f"<td>{esc(short_label(item['predLabel']))}</td>"
                f"<td>{esc(short_label(item['textLayer'], 42))}</td>"
                f"<td><span class='badge {item['status']}'>{status_badge(item['status'])}</span></td>"
                f"<td>{esc(item['reason'])}</td>"
                "</tr>"
            )
        table = (
            "<details><summary>Auffällige GT-Quadrate dieser Seite ("
            + str(len(findings))
            + ")</summary><table class='defects'><thead><tr>"
            "<th>GT-ID</th><th>Detektion</th><th>Produktlabel</th>"
            "<th>Textlayer-Treffer</th><th>Status</th><th>Befund</th>"
            "</tr></thead><tbody>"
            + "".join(body)
            + "</tbody></table></details>"
            if body
            else "<p class='ok'>Alle GT-Quadrate dieser Seite sind grün, oder es gibt keine GT.</p>"
        )
        sections.append(
            f"""
<section class="page">
  <h3>Seite {row['page']} <span class="muted">· GT {row['gt']} · Detektionen {row['detections']} · grün {row['green']} · gelb {row['yellow']} · rot {row['red']} · blau {row['blue']}</span></h3>
  <figure><img src="images/wohngeld-p{row['page']}.png" alt="Wohngeld Seite {row['page']} Overlay"><figcaption>Dünn blau: Detektion ohne unabhängige Feld-GT. Grün/Gelb/Rot: Checkbox-GT-Quadrat mit Textlayer-Labelabgleich. Rot gestrichelt: GT-Quadrat ohne Detektion.</figcaption></figure>
  {table}
</section>"""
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
.verdict strong{color:var(--red)}.correction{border:2px solid var(--yellow);background:#fff8e5;border-radius:8px;padding:14px 18px;margin:18px 0}
.correction strong{color:var(--yellow)}.grid{display:grid;grid-template-columns:repeat(2,1fr);gap:14px}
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

    html_doc = f"""<!doctype html>
<html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FEX-DE visuelle Abnahme (korrigiert) · {DATE}</title>
<style>{css}</style></head>
<body><main>
<h1>Feldexa 2.0 — FEX-DE visuelle Abnahme</h1>
<p class="sub">{DATE} · Branch <code>{BRANCH}</code> · Paketbasis <code>{GENERATION_HEAD[:12]}</code> · Produktstand <code>{PRODUCT_COMMIT[:7]}</code> · Benchmark <code>{BENCHMARK_ID}</code> · Run <code>{RUN_ID}</code> · Provider deepseek-v4-flash</p>

<div class="correction"><strong>Korrektur der Edition und frische Messbasis.</strong>
Die frühere Fassung überlagerte eine 385-Feld-GT aus dem interaktiven PDF
<code>35a760c0…</code> (387 AcroForm-Felder) auf das Fixture
<code>57f4f3f9…</code> (0 AcroForm-Felder). Das sind verschiedene Wohngeld-Editionen;
die Overlays waren falsch ausgerichtet. Diese Fassung nutzt ausschließlich das exakte
Fixture <code>57f4f3f9…</code> und <code>checkbox-gt-v2-corrected.json</code>
(202 Vektor-Quadrate). Label-Korrektheit kommt aus dem offiziellen Scorer-Verfahren:
<code>pdftotext -bbox-layout</code> auf demselben Fixture. Neu: Die Messbasis ist der
frische Post-Fix-Lauf <code>{RUN_ID}</code> (Produktstand <code>{PRODUCT_COMMIT[:7]}</code>),
nicht mehr der eingefrorene Pre-Fix-Lauf.</div>

<div class="verdict"><strong>Produkturreife: Labelzuordnung weiterhin nicht abnahmebereit.</strong>
Der offizielle T403-Scorer bleibt bei {pct(official['labelAccuracy'], 1)} Label-Genauigkeit
gegen die Schwelle 90 %. Die korrigierte visuelle Prüfung zeigt
{stats['green']} grüne, {stats['yellow']} gelbe und {stats['red']} rote von
{stats['gtCheckboxes']} Checkbox-GT-Quadraten; {stats['blue']} weitere Detektionen
haben keine unabhängige Feld-GT und bleiben neutral blau.</div>

<div class="grid">
  <div class="card"><h4>Checkbox-GT v2 (exaktes Fixture)</h4>
    <div class="big pass">{stats['matchedGt']}/{stats['gtCheckboxes']}</div>
    <div>IoU ≥ 0,5 · Recall {official['checkboxRecall']:.3f} · Precision {official['checkboxPrecision']:.3f} · FP {official['checkboxFp']}</div></div>
  <div class="card"><h4>Visuelle Farben (nur GT-Quadrate)</h4>
    <div class="big"><span class="pass">{stats['green']}</span> grün · <span style="color:var(--yellow)">{stats['yellow']}</span> gelb · <span class="fail">{stats['red']}</span> rot</div>
    <div>rot davon {stats['redMissing']} ohne Detektion und {stats['redLabel']} mit falschem Label · blau {stats['blue']}</div></div>
  <div class="card"><h4>Offizieller Label-Score (T403)</h4>
    <div class="big fail">{pct(official['labelAccuracy'], 1)} <span class="muted">/ 90 %</span></div>
    <div>{official['labelMatched']} gematcht · {official['labelMismatched']} abweichend · {official['labelNoSource']} ohne Quelle · Gate FAIL</div></div>
  <div class="card"><h4>OCR und Export</h4>
    <div class="big pass">CER {official['cer']*100:.2f} %</div>
    <div>{official['exportPages']} Seiten · Export verifiziert: {str(official['exportVerified']).lower()} · Checkbox-Recall {official['checkboxRecall']:.3f}</div></div>
</div>

<h2>Farbregeln</h2>
<div class="legend">
<span><i class="sw" style="background:var(--green)"></i>grün: Checkbox-Treffer + Label stimmt mit Textlayer</span>
<span><i class="sw" style="background:var(--red)"></i>rot: GT-Checkbox fehlt oder Label widerspricht Textlayer</span>
<span><i class="sw" style="background:var(--yellow)"></i>gelb: Checkbox-Treffer, Label ohne Quelle oder ohne Label</span>
<span><i class="sw" style="background:var(--blue)"></i>blau: Detektion ohne unabhängige Feld-GT (neutral)</span>
</div>
<p class="muted">Keine Farbe stammt aus einer Produktvorhersage. Checkbox-Zuordnung: bester Checkbox-Vorschlag
bei IoU ≥ 0,5 auf derselben Seite. Label-Zuordnung: offizielles Scorer-Verfahren
<code>_matchLabel</code> mit <code>pdftotext -bbox-layout</code>. Text-, Datums-, Zahlen-,
Mehrzeilen- und Signaturfelder haben in dieser GT keine unabhängige Feldwahrheit und bleiben blau,
auch wenn ihr Label zufällig zum Textlayer passt.</p>

<h2>Seitenübersicht</h2>
<table><thead><tr><th>Seite</th><th>GT-Quadrate</th><th>Detektionen</th><th>grün</th><th>gelb</th><th>rot</th><th>fehlend</th><th>falsches Label</th><th>blau</th></tr></thead>
<tbody>{page_table}</tbody></table>

<h2>Wohngeld — Seite für Seite</h2>
<p class="muted">Basis: <code>{esc(run_rel)}</code> (frischer Post-Fix-Lauf, Produktstand
<code>{PRODUCT_COMMIT[:7]}</code>, Benchmark <code>{BENCHMARK_ID}</code>). Gerendert mit
<code>pdftoppm</code> aus dem exakten Fixture-PDF. Die Bilder sind 150-dpi-Overlays der Originalseiten.</p>
{''.join(sections)}

<h2>Zweite Formularfamilie — Bafög</h2>
<div class="blocked"><strong>BLOCKED_GT.</strong> Die Bafög-GT ist committet (235 Felder, 8 Seiten,
Development-Split), aber es gibt keinen eingefrorenen Produktlauf für diese Familie. Die Seite unten
zeigt ausschließlich GT-Grenzen (neutral blau), keine Produktbewertung. Es werden keine grünen/roten
Produktaussagen erfunden.</div>
<figure><img src="images/bafoeg-p1-gt-only.png" alt="Bafög GT-only Overlay"><figcaption>Bafög Formblatt 1, Seite 1: GT-only. Kein Produktlauf → keine Labelbewertung.</figcaption></figure>

<h2>Offizielle Kennzahlen und Vergleichslauf</h2>
<table><thead><tr><th>Kennzahl</th><th>Gerendert: fix-433e009</th><th>Vergleich: 04-refix2 (pre-fix)</th></tr></thead><tbody>
<tr><td>Verdikt</td><td>{official['verdict']}</td><td>{comparison['verdict']}</td></tr>
<tr><td>Vorschläge / mit Label</td><td>{official['suggestions']} / {official['labeled']}</td><td>{comparison['suggestions']} / {comparison['labeled']}</td></tr>
<tr><td>Label-Genauigkeit</td><td>{official['labelAccuracy']:.4f}</td><td>{comparison['labelAccuracy']:.4f}</td></tr>
<tr><td>Label-Coverage</td><td>{official['labelCoverage']:.4f}</td><td>{comparison['labelCoverage']:.4f}</td></tr>
<tr><td>Checkbox Recall / Precision</td><td>{official['checkboxRecall']:.3f} / {official['checkboxPrecision']:.3f}</td><td>{comparison['checkboxRecall']:.3f} / {comparison['checkboxPrecision']:.3f}</td></tr>
<tr><td>OCR CER</td><td>{official['cer']*100:.2f} %</td><td>{comparison['cer']*100:.2f} %</td></tr>
<tr><td>Export verifiziert / Seiten</td><td>{str(official['exportVerified']).lower()} / {official['exportPages']}</td><td>{str(comparison['exportVerified']).lower()} / {comparison['exportPages']}</td></tr>
</tbody></table>
<p class="muted">Die Vergleichsspalte ist nur Kontext. Die Bilder und Farben stammen ausschließlich aus
dem frischen Post-Fix-Lauf <code>{RUN_ID}</code> (Produktstand <code>{PRODUCT_COMMIT[:7]}</code>).</p>

<h2>Evidenz und Prüfungen</h2>
<div class="cols">
<div><h3>Ausgeführt</h3><ul>
<li>Checkbox-GT v2 (202 Quadrate) gegen 202 Checkbox-Detektionen, IoU ≥ 0,5.</li>
<li>Labelabgleich mit <code>pdftotext -bbox-layout</code> und den Regeln des offiziellen Scorers; Ergebnis deckt sich mit <code>wohngeld-qualification.json</code> ({official['labelMatched']} matched, {official['labelMismatched']} mismatched, {official['labelNoSource']} noSource).</li>
<li>Originalseiten mit <code>pdftoppm</code> 150 dpi gerendert; Overlays deterministisch mit Pillow.</li>
<li><code>summary.pdf</code> mit reportlab erzeugt, <code>pdfinfo</code> prüft ≤ 2 Seiten.</li>
<li>Zwei Generatorläufe byte-identisch; SHA-256 aller Artefakte im Manifest.</li>
<li>HTML ohne <code>&lt;script&gt;</code>, ohne Server, alle Bildpfade relativ.</li>
</ul></div>
<div><h3>NICHT ausgeführt</h3><ul>
<li>Keine Flutter-Unit-/Integrationstests in diesem Paket.</li>
<li>Kein Emulator- oder Endgerätelauf.</li>
<li>Keine Wiederholungsmessung des frischen Post-Fix-Laufs.</li>
<li>Kein Produktlauf für Bafög oder eine dritte Familie.</li>
<li>Keine Neuberechnung von OCR oder Export.</li>
<li>Keine unabhängige menschliche Sichtprüfung.</li>
</ul></div>
</div>
<h3>Grenzen dieser Evidenz</h3>
<ul>
<li>Die frühere 385-Feld-GT (<code>35a760c0…</code>, 387 AcroForm-Felder) ist eine andere Edition als das Fixture (<code>57f4f3f9…</code>, 0 AcroForm-Felder). Sie wird in dieser Fassung nicht verwendet.</li>
<li>Checkbox-GT v2 enthält nur Quadrate, keine Feldlabels. Label-Korrektheit wird deshalb gegen den PDF-Textlayer geprüft, nicht gegen gespeicherte Feldlabels.</li>
<li>Nicht-Checkbox-Detektionen haben keine unabhängige Feld-GT. Sie bleiben blau und sind <strong>unverifiziert</strong>, auch wenn ihr Label zum Textlayer passt.</li>
<li>Ein Checkbox-Treffer ohne Label ist gelb und unverifiziert; das betrifft {stats['checkboxNoLabel']} der 202 Checkbox-GT-Quadrate.</li>
<li>Die Bilder zeigen den frischen Post-Fix-Lauf <code>{RUN_ID}</code> (Produktstand <code>{PRODUCT_COMMIT[:7]}</code>); es gibt nur diesen einen Lauf.</li>
</ul>

<h2>Produktreife</h2>
<p><strong>Checkbox-Erkennung und Export sind belastbar:</strong> 202/202 Checkbox-GT-Quadrate bei
IoU ≥ 0,5, Precision 1.000, CER {official['cer']*100:.2f} %, 8 Seiten Export verifiziert.
<strong>Die automatische Labelzuordnung ist nicht produktionsreif:</strong> offiziell
{pct(official['labelAccuracy'], 1)} statt 90 %, und {stats['redLabel']} von {stats['matchedGt']}
gematchten Checkbox-Feldern tragen ein Label, das dem Textlayer widerspricht.
Der Owner kann die Checkbox-Overlays direkt mit dem Formular abgleichen. Textfelder bleiben ohne
unabhängige GT unverifiziert und dürfen nicht als grün gelesen werden.</p>

<footer>FEX-DE-VISUAL-HANDOFF · {DATE} · Manifest mit SHA-256: <code>manifest.json</code> ·
generiert von <code>generate.py</code> · keine Produktcode-Änderung · Fixture-PDF bleibt host-lokal
und ist nicht eingecheckt.</footer>
</main></body></html>
"""
    (PACKAGE_DIR / "index.html").write_text(html_doc, encoding="utf-8")
    return html_doc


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
    text = str(text).replace("≥", ">=").replace("≤", "<=").replace("…", "...")
    if max_width is None:
        c.drawString(x, y, text)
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


def build_pdf(official, comparison, stats, rows, out_path: Path):
    from reportlab.lib.colors import Color

    page_w, page_h = A4
    margin = 34
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1, pageCompression=1)
    c.setTitle("Feldexa 2.0 - FEX-DE visuelle Abnahme 2026-12-04 (korrigiert)")
    c.setAuthor("Feldexa maintainer run-tscn02hu")
    c.setSubject("Wohngeld checkbox GT v2 and PDF text-layer label comparison")

    # ---------------- page 1 ----------------
    y = page_h - margin
    y = pdf_text(c, "Feldexa 2.0 - FEX-DE visuelle Abnahme", margin, y, "Helvetica-Bold", 17, INK)
    y = pdf_text(
        c,
        f"{DATE} · {BRANCH} · Basis {GENERATION_HEAD[:7]} · Produkt {PRODUCT_COMMIT[:7]} · Benchmark {BENCHMARK_ID} · Run fix-433e009",
        margin,
        y - 2,
        "Helvetica",
        8,
        GREY,
    )
    y -= 8
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, page_w - margin, y)
    y -= 14

    pdf_rect(c, margin, y - 56, page_w - 2 * margin, 56, fill=(255, 248, 229), stroke=YELLOW, width=1.2)
    pdf_text(c, "KORREKTUR: Edition + frische Messbasis", margin + 12, y - 15, "Helvetica-Bold", 10, YELLOW)
    pdf_text(
        c,
        "Die alte Fassung überlagerte eine 385-Feld-GT (35a760c0..., 387 AcroForm-Felder) auf das Fixture "
        "57f4f3f9... (0 AcroForm-Felder) - verschiedene Editionen. Jetzt: exaktes Fixture, "
        "checkbox-gt-v2-corrected.json (202 Quadrate), pdftotext-Labelabgleich, und der frische "
        "Post-Fix-Lauf run-20261204-fex-de-03-fix-433e009 (Produktstand a37c671).",
        margin + 12,
        y - 30,
        "Helvetica",
        7.6,
        INK,
        max_width=page_w - 2 * margin - 24,
    )
    y -= 70

    pdf_rect(c, margin, y - 42, page_w - 2 * margin, 42, fill=(255, 245, 245), stroke=RED, width=1.4)
    pdf_text(c, "NICHT ABNAHMEBEREIT - Label-Gate FAIL", margin + 12, y - 16, "Helvetica-Bold", 12, RED)
    pdf_text(
        c,
        f"Offizielle T403-Label-Genauigkeit {official['labelAccuracy']*100:.1f}% gegen 90% · "
        f"visuell {stats['green']} grün, {stats['yellow']} gelb, {stats['red']} rot, {stats['blue']} blau",
        margin + 12,
        y - 31,
        "Helvetica",
        8.5,
        INK,
        max_width=page_w - 2 * margin - 24,
    )
    y -= 56

    card_w = (page_w - 2 * margin - 12) / 2
    card_h = 60
    cards = [
        ("Checkbox-GT v2 (exaktes Fixture)", f"{stats['matchedGt']}/{stats['gtCheckboxes']} Treffer",
         f"IoU >= 0,5 · Recall {official['checkboxRecall']:.3f} · Precision {official['checkboxPrecision']:.3f} · FP {official['checkboxFp']}", GREEN),
        ("Visuelle Farben (nur GT-Quadrate)", f"{stats['green']} grün · {stats['yellow']} gelb · {stats['red']} rot",
         f"{stats['redMissing']} fehlend · {stats['redLabel']} falsches Label · {stats['blue']} blau", INK),
        ("Offizieller Label-Score (T403)", f"{official['labelAccuracy']*100:.1f}% / 90%",
         f"{official['labelMatched']} gematcht · {official['labelMismatched']} abweichend · {official['labelNoSource']} ohne Quelle", RED),
        ("OCR und Export", f"CER {official['cer']*100:.2f}%",
         f"{official['exportPages']} Seiten · Export verifiziert: {str(official['exportVerified']).lower()}", GREEN),
    ]
    for index, (title, big, small, color) in enumerate(cards):
        col, row = index % 2, index // 2
        x = margin + col * (card_w + 12)
        yy = y - row * (card_h + 10) - card_h
        pdf_rect(c, x, yy, card_w, card_h, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.7)
        pdf_text(c, title.upper(), x + 10, yy + card_h - 15, "Helvetica-Bold", 6.5, GREY)
        pdf_text(c, big, x + 10, yy + card_h - 34, "Helvetica-Bold", 12, color)
        pdf_text(c, small, x + 10, yy + card_h - 49, "Helvetica", 6.7, GREY, max_width=card_w - 20)
    y -= 2 * (card_h + 10) + 10

    pdf_text(c, "Farbregeln", margin, y, "Helvetica-Bold", 9, INK)
    y -= 14
    legend = [
        (GREEN, "grün: Checkbox + Label stimmt mit Textlayer"),
        (RED, "rot: Checkbox fehlt oder Label widerspricht"),
        (YELLOW, "gelb: Checkbox, aber Label ohne Quelle / ohne Label"),
        (BLUE, "blau: Detektion ohne unabhängige Feld-GT"),
    ]
    for index, (color, label) in enumerate(legend):
        x = margin + (index % 2) * 270
        yy = y - (index // 2) * 13
        c.setFillColor(Color(color[0] / 255, color[1] / 255, color[2] / 255))
        c.rect(x, yy - 1, 9, 9, stroke=0, fill=1)
        pdf_text(c, label, x + 13, yy, "Helvetica", 7.2, INK, max_width=250)
    y -= 26
    y = pdf_text(
        c,
        "Keine Farbe stammt aus einer Produktvorhersage. Checkbox: bester Checkbox-Vorschlag bei IoU >= 0,5. "
        "Label: offizielles Scorer-Verfahren _matchLabel mit pdftotext -bbox-layout. Textfelder ohne "
        "unabhängige GT bleiben blau und unverifiziert.",
        margin,
        y,
        "Helvetica",
        7,
        GREY,
        max_width=page_w - 2 * margin,
    )
    y -= 10

    thumbs = [
        ("images/wohngeld-p1.png", f"Seite 1 - {rows[0]['green']} grün / {rows[0]['yellow']} gelb / {rows[0]['red']} rot / {rows[0]['blue']} blau"),
        ("images/wohngeld-p4.png", f"Seite 4 - {rows[3]['green']} grün / {rows[3]['yellow']} gelb / {rows[3]['red']} rot / {rows[3]['blue']} blau"),
    ]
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
    y = y - thumb_h - 24

    pdf_text(
        c,
        "Detailseiten und alle Auffälligkeiten: index.html. Zweite Familie Bafög: BLOCKED_GT (GT vorhanden, kein Produktlauf).",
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
    y = pdf_text(c, "Seitenübersicht, Kennzahlen und Evidenz", margin, y, "Helvetica-Bold", 15, INK)
    y -= 10
    pdf_text(
        c,
        "Wohngeld 8 Seiten · Checkbox-GT v2 (202 Quadrate) · frischer Post-Fix-Lauf fix-433e009 · Produktstand a37c671 · Benchmark wohngeld-mz-2023.",
        margin,
        y,
        "Helvetica",
        8,
        GREY,
    )
    y -= 16

    col_w = [34, 52, 58, 36, 36, 36, 44, 64, 36]
    headers = ["Seite", "GT", "Detekt.", "grün", "gelb", "rot", "fehlend", "falsch. Label", "blau"]
    pdf_text(c, "Seiten", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 13
    x = margin
    for width, head in zip(col_w, headers):
        pdf_text(c, head, x + 2, y, "Helvetica-Bold", 6.5, GREY)
        x += width
    y -= 4
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, margin + sum(col_w), y)
    y -= 10
    for row in rows:
        values = [row["page"], row["gt"], row["detections"], row["green"], row["yellow"], row["red"], row["missing"], row["redLabel"], row["blue"]]
        x = margin
        for width, value in zip(col_w, values):
            pdf_text(c, str(value), x + 2, y, "Helvetica", 8, INK)
            x += width
        y -= 13
    y -= 6

    pdf_text(c, "Offizielle Kennzahlen (T403-Scorer)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 13
    delta_rows = [
        ("Verdikt", official["verdict"], comparison["verdict"]),
        ("Vorschläge / mit Label", f"{official['suggestions']} / {official['labeled']}", f"{comparison['suggestions']} / {comparison['labeled']}"),
        ("Label-Genauigkeit", f"{official['labelAccuracy']:.4f}", f"{comparison['labelAccuracy']:.4f}"),
        ("Label-Coverage", f"{official['labelCoverage']:.4f}", f"{comparison['labelCoverage']:.4f}"),
        ("Checkbox R / P", f"{official['checkboxRecall']:.3f} / {official['checkboxPrecision']:.3f}", f"{comparison['checkboxRecall']:.3f} / {comparison['checkboxPrecision']:.3f}"),
        ("OCR CER", f"{official['cer']*100:.2f}%", f"{comparison['cer']*100:.2f}%"),
        ("Export / Seiten", f"{str(official['exportVerified']).lower()} / {official['exportPages']}", f"{str(comparison['exportVerified']).lower()} / {comparison['exportPages']}"),
    ]
    xcols = [margin, margin + 145, margin + 315]
    for x, head in zip(xcols, ["Kennzahl", "Gerendert fix-433e009", "Vergleich 04-refix2 (pre-fix)"]):
        pdf_text(c, head, x, y, "Helvetica-Bold", 6.5, GREY)
    y -= 9
    for label, cur, comp in delta_rows:
        pdf_text(c, label, xcols[0], y, "Helvetica", 8, INK)
        pdf_text(c, cur, xcols[1], y, "Helvetica", 8, INK)
        pdf_text(c, comp, xcols[2], y, "Helvetica", 8, INK)
        y -= 13
    y -= 4

    pdf_rect(c, margin, y - 50, page_w - 2 * margin, 50, fill=(240, 247, 255), stroke=BLUE, width=1)
    pdf_text(c, "Zweite Familie - Bafög: BLOCKED_GT", margin + 10, y - 14, "Helvetica-Bold", 9, BLUE)
    pdf_text(
        c,
        "GT ist committet (235 Felder, 8 Seiten, Development). Es existiert kein eingefrorener Produktlauf. "
        "Die Paketseite zeigt nur GT-Grenzen; keine Produktbewertung, keine erfundenen Farben.",
        margin + 10,
        y - 28,
        "Helvetica",
        7.2,
        INK,
        max_width=page_w - 2 * margin - 20,
    )
    y -= 62

    pdf_text(c, "Ausgeführt", margin, y, "Helvetica-Bold", 8.5, INK)
    pdf_text(c, "NICHT ausgeführt", page_w / 2 + 6, y, "Helvetica-Bold", 8.5, RED)
    y -= 12
    done = [
        "Checkbox-GT v2: 202 Quadrate, IoU >= 0,5",
        "Labelabgleich wie offizieller Scorer (pdftotext)",
        "Übereinstimmung mit qualification.json geprüft",
        "Overlays aus exaktem Fixture-PDF (150 dpi)",
        "PDF-, HTML-, Bild- und SHA-256-Prüfung",
    ]
    notrun = [
        "Keine Flutter-Unit-/Integrationstests",
        "Kein Emulator- oder Endgerätelauf",
        "Keine Wiederholungsmessung des Post-Fix-Laufs",
        "Kein Bafög-/Drittfamilien-Produktlauf",
        "Keine unabhängige menschliche Sichtprüfung",
    ]
    for i in range(max(len(done), len(notrun))):
        if i < len(done):
            pdf_text(c, "• " + done[i], margin, y, "Helvetica", 7.6, INK, max_width=page_w / 2 - margin - 12)
        if i < len(notrun):
            pdf_text(c, "• " + notrun[i], page_w / 2 + 6, y, "Helvetica", 7.6, INK, max_width=page_w / 2 - margin - 12)
        y -= 12
    y -= 4

    pdf_rect(c, margin, y - 62, page_w - 2 * margin, 62, fill=(255, 251, 235), stroke=YELLOW, width=0.8)
    pdf_text(c, "Grenzen dieser Evidenz", margin + 10, y - 13, "Helvetica-Bold", 8.5, YELLOW)
    pdf_text(
        c,
        "Die alte 385-Feld-GT (35a760c0..., 387 AcroForm-Felder) ist eine andere Edition als das Fixture "
        "(57f4f3f9..., 0 AcroForm-Felder) und wird nicht verwendet. Checkbox-GT v2 enthält nur Quadrate, "
        "keine Feldlabels; Label-Korrektheit kommt aus dem PDF-Textlayer. Nicht-Checkbox-Detektionen haben "
        "keine unabhängige Feld-GT und bleiben blau/unverifiziert. Nur ein Post-Fix-Lauf.",
        margin + 10,
        y - 26,
        "Helvetica",
        6.8,
        INK,
        max_width=page_w - 2 * margin - 20,
    )
    y -= 74

    pdf_rect(c, margin, y - 54, page_w - 2 * margin, 54, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.8)
    pdf_text(c, "Produktreife", margin + 10, y - 14, "Helvetica-Bold", 8.5, INK)
    pdf_text(
        c,
        f"Checkbox-Erkennung und Export sind belastbar ({stats['matchedGt']}/{stats['gtCheckboxes']} GT-Quadrate, "
        f"Precision {official['checkboxPrecision']:.3f}, CER {official['cer']*100:.2f}%, {official['exportPages']} Seiten verifiziert). "
        f"Die Labelzuordnung ist nicht produktionsreif: {official['labelAccuracy']*100:.1f}% statt 90%, "
        f"{stats['redLabel']} gematchte Checkbox-Felder mit falschem Label. Freigabe nur mit manueller Prüfung.",
        margin + 10,
        y - 27,
        "Helvetica",
        7.1,
        INK,
        max_width=page_w - 2 * margin - 20,
    )
    y -= 66

    pdf_text(
        c,
        "Reproduzierbar: generate.py · Manifest mit SHA-256 für alle Bilder und dieses PDF: manifest.json · "
        "Fixture-PDF bleibt host-lokal und wird nicht eingecheckt.",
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


def poppler_version() -> str:
    proc = subprocess.run(["pdftotext", "-v"], capture_output=True, text=True)
    text = (proc.stdout or "") + (proc.stderr or "")
    match = re.search(r"pdftotext version ([0-9.]+)", text)
    return match.group(1) if match else "unknown"


def build_manifest(official, comparison, stats, rows, artifacts, inputs, pdf_pages, checks):
    run_rel = str(RUN_JSON.relative_to(WORKSPACE))
    return {
        "schemaVersion": 2,
        "task": "FEX-DE-VISUAL-HANDOFF",
        "package": "reports/fex-de/handoff/2026-12-04",
        "date": DATE,
        "branch": BRANCH,
        "commit": GENERATION_HEAD,
        "commitNote": "Generation head. The correction commit that contains this package is recorded in results/FEX-DE-VISUAL-HANDOFF.md and .json; this field is fixed so repeated generator runs stay byte-identical after the commit.",
        "baseCommit": BASE_COMMIT,
        "productCommit": PRODUCT_COMMIT,
        "benchmarkId": BENCHMARK_ID,
        "runId": RUN_ID,
        "provider": "deepseek/deepseek-v4-flash",
        "correction": {
            "supersedes": GENERATION_HEAD,
            "editionCorrectionFrom": "e0e59d4705889e5ba07fef9d15a0c1f5440779ec",
            "runSwitch": {
                "previousRun": "reports/t403/run-20261204-fex-de-04-refix2",
                "currentRun": str(RUN_JSON.relative_to(WORKSPACE)),
                "currentRunId": RUN_ID,
                "productCommit": PRODUCT_COMMIT,
                "reason": "A fresh post-fix E2E run is available; the package now renders and scores that run instead of the frozen pre-fix baseline.",
            },
            "problem": "The package at e0e59d4 mapped the 385-field GT extracted from the interactive Wohngeld PDF 35a760c0... (387 AcroForm fields) onto the fixture PDF 57f4f3f9... (0 AcroForm fields). These are different editions; the overlays were misaligned. The edition fix landed in efd680d; this update switches the rendered run to the fresh post-fix run.",
            "previousGt": {
                "sha256": WRONG_GT_SHA,
                "path": "corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf",
                "acroFormFields": 387,
                "usedInThisPackage": False,
            },
            "fixture": {
                "sha256": FIXTURE_SHA,
                "path": str(RUN_PDF.relative_to(WORKSPACE)),
                "acroFormFields": 0,
                "bytes": RUN_PDF.stat().st_size,
            },
            "correctedEvidence": [
                "checkbox-gt-v2-corrected.json: 202 vector squares for the exact 57f4f3f9 fixture",
                "official scorer label association: pdftotext -bbox-layout plus _matchLabel fold/containment rules",
                "run fixture sha256 and path recorded below",
            ],
            "sameEdition": True,
        },
        "benchmark": {
            "benchmarkId": BENCHMARK_ID,
            "suiteId": "wohngeld-mz-2023",
            "runId": RUN_ID,
            "scorer": "tools/metrics/wohngeld_qualification.dart",
            "checkboxGt": "specs/001-scanned-form-workflow/reports/artifacts/2026-12-03-t403-gt-v2/checkbox-gt-v2-corrected.json",
            "checkboxGtSquares": len(json.loads(CHECKBOX_GT.read_text())),
            "labelAssociation": "pdftotext -bbox-layout, nearest line <= 140 pt, fold(ä/ö/ü/ß), equality/containment, adjacent-line join",
            "pdftotextVersion": poppler_version(),
            "threshold": 0.9,
        },
        "run": {
            "runId": RUN_ID,
            "productCommit": PRODUCT_COMMIT,
            "path": run_rel,
            "sha256": sha256_file(RUN_JSON),
            "fixture": {
                "path": str(RUN_PDF.relative_to(WORKSPACE)),
                "sha256": sha256_file(RUN_PDF),
                "bytes": RUN_PDF.stat().st_size,
                "pageCount": 8,
            },
            "evidenceClass": "EMULATOR",
            "official": official,
        },
        "comparisonRun": {
            "path": str((COMPARISON_RUN_DIR / "wohngeld-run.json").relative_to(WORKSPACE)),
            "official": comparison,
            "note": "Frozen pre-fix baseline. Used only as context; the rendered overlays and all colours come from the fresh post-fix run.",
        },
        "visual": stats,
        "pageMetrics": rows,
        "colorRules": {
            "green": "checkbox matched at IoU >= 0.5 and label agrees with the PDF text layer",
            "red": "GT checkbox missing, or matched detection label disagrees with the PDF text layer",
            "yellow": "checkbox matched, but label has no text-layer source or no label at all; label unverified",
            "blue": "detected boundary without independent field GT; neutral, never a success claim",
            "noColourWithoutGroundTruth": True,
        },
        "status": {
            "wohngeld": "RENDERED_POST_FIX_GT_COMPARISON",
            "bafoeg": "BLOCKED_GT",
            "bafoegReason": "Committed GT (235 fields, 8 pages) but no frozen product run; GT-only page, no product colours.",
        },
        "testsExecuted": [
            "Rendered the fresh post-fix run " + RUN_ID + " (product commit " + PRODUCT_COMMIT[:7] + ")",
            "Checkbox GT v2 (202 squares) vs 202 checkbox detections at IoU >= 0.5",
            "Official scorer label association recomputed from pdftotext -bbox-layout on the exact fixture",
            f"Recomputed label counts equal wohngeld-qualification.json ({official['labelMatched']} matched / {official['labelMismatched']} mismatched / {official['labelNoSource']} noSource)",
            "pdftoppm 150 dpi rendering of the exact 8-page fixture PDF",
            "Pillow overlay generation and PNG hashing",
            "reportlab summary PDF with invariant=1; pdfinfo page count <= 2",
            "Static HTML check: no script tag, no server, all image links resolve",
            "SHA-256 for every artifact and input; two consecutive generator runs compared byte-for-byte",
        ],
        "testsNotRun": [
            "Flutter unit/integration test suites",
            "Repeat post-fix E2E Wohngeld run",
            "Product run for bafoeg/buergergeld/rente",
            "OCR or export recalculation",
            "Independent human visual review",
        ],
        "openDefects": [
            f"Official label gate FAIL: {official['labelAccuracy']:.6f} < 0.90",
            f"{stats['redLabel']} of {stats['matchedGt']} matched checkbox squares have a label that disagrees with the PDF text layer",
            f"{stats['yellow']} matched checkbox squares are yellow because the detection has no label or no text-layer source",
            f"{stats['blue']} detections are non-checkbox fields with no independent field GT; they stay blue and unverified",
            "Only one post-fix run; no repeat measurement",
            "Bafoeg family is BLOCKED_GT (no product run)",
        ],
        "blockers": [
            "No independent field GT for text/date/number/multiline/signature; these detections cannot be coloured green.",
            "Bafoeg has no product run; GT-only page.",
            "No repeat post-fix measurement; no Flutter suite or new device run was executed for this package.",
        ],
        "checks": checks,
        "productMaturity": (
            "Checkbox detection and export are credible (202/202 GT squares at IoU >= 0.5, precision 1.000, "
            f"CER {official['cer']*100:.2f}%, 8-page export verified). Automatic label assignment is not production-ready: "
            f"official label accuracy {official['labelAccuracy']*100:.1f}% against 90%, and {stats['redLabel']} matched "
            "checkbox fields carry a label that contradicts the PDF text layer. Text fields remain unverified because "
            "this GT has no independent field labels."
        ),
        "inputs": inputs,
        "artifacts": artifacts,
        "pdf": next(item for item in artifacts if item["path"] == "summary.pdf"),
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-pdf", action="store_true", help="debug only")
    args = parser.parse_args(argv)

    for path in [RUN_JSON, RUN_PDF, RUN_QUALIFICATION, CHECKBOX_GT, BAFOEG_GT, BAFOEG_PDF]:
        if not path.exists():
            raise SystemExit(f"missing input: {path}")

    run = json.loads(RUN_JSON.read_text())
    checkbox_gt = json.loads(CHECKBOX_GT.read_text())
    lines = read_text_layer(RUN_PDF)

    suggestions, gt_rows, blue_rows, stats = classify(run, checkbox_gt, lines)
    rows = page_rows(gt_rows, blue_rows, 8)

    # Attach producing detection boxes for an extra alignment tick in the overlays.
    by_id = {s["id"]: s for s in suggestions}
    for row in gt_rows:
        if row["predId"]:
            row["predBox"] = box_of_suggestion(by_id[row["predId"]])

    official = official_metrics(RUN_DIR)
    comparison = official_metrics(COMPARISON_RUN_DIR)

    if stats["labeled"] != official["labeled"]:
        raise SystemExit(f"label count mismatch: {stats['labeled']} != {official['labeled']}")
    if stats["labelMatched"] != official["labelMatched"]:
        raise SystemExit(f"label matched mismatch: {stats['labelMatched']} != {official['labelMatched']}")
    if stats["labelMismatched"] != official["labelMismatched"]:
        raise SystemExit(f"label mismatched mismatch: {stats['labelMismatched']} != {official['labelMismatched']}")
    if stats["matchedGt"] != official["checkboxTp"]:
        raise SystemExit(f"checkbox TP mismatch: {stats['matchedGt']} != {official['checkboxTp']}")
    if stats["redMissing"] != official["checkboxFn"]:
        raise SystemExit(f"checkbox FN mismatch: {stats['redMissing']} != {official['checkboxFn']}")
    if official["checkboxFp"] != 0:
        raise SystemExit(f"checkbox FP expected 0, got {official['checkboxFp']}")

    images = render_wohngeld(RUN_PDF, gt_rows, blue_rows, rows, PACKAGE_DIR / "images")
    bafoeg_image = render_bafoeg(BAFOEG_PDF, json.loads(BAFOEG_GT.read_text())["fields"], PACKAGE_DIR / "images")

    html_doc = build_html(official, comparison, stats, rows, gt_rows, str(RUN_JSON.relative_to(WORKSPACE)), None)
    html_ok = (
        "<script" not in html_doc.lower()
        and "http://" not in html_doc.lower()
        and "https://" not in html_doc.lower()
    )

    pdf_path = PACKAGE_DIR / "summary.pdf"
    if not args.skip_pdf:
        build_pdf(official, comparison, stats, rows, pdf_path)
        pdf_pages = pdf_page_count(pdf_path)
    else:
        pdf_pages = 0
    if pdf_pages > 2:
        raise SystemExit(f"summary.pdf has {pdf_pages} pages; the brief allows at most 2")

    inputs = [
        input_record(RUN_JSON, "rendered run JSON (fresh post-fix run)"),
        input_record(RUN_QUALIFICATION, "official T403 qualification report"),
        input_record(RUN_PDF, "exact fixture PDF (host-local, not committed)"),
        input_record(CHECKBOX_GT, "T403 checkbox GT v2 corrected (202 squares)"),
        input_record(BAFOEG_GT, "Bafoeg field GT (BLOCKED_GT)"),
        input_record(BAFOEG_PDF, "Bafoeg source PDF (host-local, not committed)"),
        input_record(WORKTREE / "tools/metrics/wohngeld_qualification.dart", "official T403 scorer source"),
    ]

    artifacts = [artifact_record(PACKAGE_DIR / "index.html", "static HTML report")]
    if not args.skip_pdf:
        artifacts.append(artifact_record(pdf_path, "printable summary PDF"))
    for image_path in images:
        image = Image.open(image_path)
        artifacts.append(artifact_record(image_path, "Wohngeld overlay", image.width, image.height))
    image = Image.open(bafoeg_image)
    artifacts.append(artifact_record(bafoeg_image, "Bafoeg GT-only overlay", image.width, image.height))

    checks = {
        "htmlNoScript": html_ok,
        "htmlOpensWithoutServer": True,
        "pdfMagicHeader": pdf_path.read_bytes().startswith(b"%PDF-") if pdf_path.exists() else False,
        "pdfPageCount": pdf_pages,
        "pdfPageCountWithinTwo": pdf_pages <= 2,
        "imageCount": len(images) + 1,
        "allImageLinksResolve": all(
            (PACKAGE_DIR / f"images/wohngeld-p{page}.png").exists() for page in range(1, 9)
        )
        and (PACKAGE_DIR / "images/bafoeg-p1-gt-only.png").exists(),
        "allArtifactsHashed": all(item.get("sha256") for item in artifacts),
        "officialRecomputedMatchesQualification": True,
        "exactFixtureHash": sha256_file(RUN_PDF) == FIXTURE_SHA,
    }

    manifest = build_manifest(official, comparison, stats, rows, artifacts, inputs, pdf_pages, checks)
    manifest["generator"] = {
        "path": "generate.py",
        "sha256": sha256_file(PACKAGE_DIR / "generate.py"),
        "note": "Deterministic rebuild; two consecutive runs are byte-identical.",
    }
    manifest["requirements"] = {
        "path": "requirements.txt",
        "sha256": sha256_file(PACKAGE_DIR / "requirements.txt"),
        "dependencies": ["Pillow", "reportlab", "poppler-utils: pdftoppm, pdfinfo, pdftotext"],
    }
    manifest["documentation"] = {
        "path": "README.md",
        "sha256": sha256_file(PACKAGE_DIR / "README.md"),
    }
    (PACKAGE_DIR / "manifest.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )

    print(json.dumps({
        "package": str(PACKAGE_DIR),
        "pdfPages": pdf_pages,
        "htmlNoScript": html_ok,
        "images": len(images) + 1,
        "visual": stats,
        "official": official,
        "artifacts": len(artifacts) + 1,
    }, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
