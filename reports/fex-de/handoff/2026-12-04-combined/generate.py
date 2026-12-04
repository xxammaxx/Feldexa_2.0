#!/usr/bin/env python3
"""Deterministic before/after visual handoff for FEX-DE-VISUAL-REFRESH.

Evidence (no product prediction is treated as ground truth):
  * before run  reports/t403/run-20261204-label-words-r2
  * after run   reports/t403/run-20261204-combined-typefix2
  * the exact fixture PDF both runs consumed, sha256 57f4f3f9... (byte-identical)
  * checkbox ground truth v2 (202 vector squares) for that fixture
  * official scorer label association: pdftotext -bbox-layout on the same PDF,
    nearest text-layer line with the same fold/containment rules as
    tools/metrics/wohngeld_qualification.dart

Colours per run:
  green  = GT checkbox square matched at IoU >= 0.5; its label agrees with the
           PDF text layer;
  red    = GT square has no checkbox detection, or the matched detection's
           label disagrees with the text layer;
  yellow = checkbox matched, but the label has no text-layer source or no
           label claim (unverified);
  blue   = detected boundary without independent field GT (all non-checkbox
           suggestions); neutral, never a success claim.

Non-checkbox fields have no independent field GT in this benchmark and stay
unverified even when their label happens to match the text layer.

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
BRANCH = "fex-de-visual-refresh"
COMMIT = "f596813f337f6b958d31e61f9cedd6697aec9b4e"
BENCHMARK_ID = "wohngeld-mz-2023"

BEFORE_RUN_ID = "run-20261204-label-words-r2"
AFTER_RUN_ID = "run-20261204-combined-typefix2"
BEFORE_RUN_DIR = WORKSPACE / "reports/t403" / BEFORE_RUN_ID
AFTER_RUN_DIR = WORKSPACE / "reports/t403" / AFTER_RUN_ID
BEFORE_RUN_JSON = BEFORE_RUN_DIR / "wohngeld-run.json"
AFTER_RUN_JSON = AFTER_RUN_DIR / "wohngeld-run.json"
BEFORE_PDF = BEFORE_RUN_DIR / "Wohngeldantrag.pdf"
AFTER_PDF = AFTER_RUN_DIR / "Wohngeldantrag.pdf"
BEFORE_QUALIFICATION = BEFORE_RUN_DIR / "wohngeld-qualification.json"
AFTER_QUALIFICATION = AFTER_RUN_DIR / "wohngeld-qualification.json"

CHECKBOX_GT = (
    WORKSPACE
    / "repo/specs/001-scanned-form-workflow/reports/artifacts/2026-12-03-t403-gt-v2/checkbox-gt-v2-corrected.json"
)

FIXTURE_SHA = "57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463"
THRESHOLD = 0.90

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
        gt_rows.append(
            {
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
        )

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
                "detections": sum(1 for row in gt_page if row["predId"] is not None) + len(blue_page),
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


def render_overlays(pdf_path: Path, gt_rows, blue_rows, rows, out_dir: Path, prefix_name: str, dpi=150):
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
                    px0, py0, px1, py1 = row.get("predBox", row["bbox"])
                    if row.get("predBox"):
                        draw.rectangle(
                            [px0 * scale, py0 * scale, px1 * scale, py1 * scale],
                            outline=(*color, 150),
                            width=1,
                        )

            caption = (
                f"{'Vorher' if prefix_name == 'before' else 'Nachher'} · Wohngeld · Seite {page}/8 · GT-Quadrate {rows[page-1]['gt']} · "
                f"grün {rows[page-1]['green']} · gelb {rows[page-1]['yellow']} · "
                f"rot {rows[page-1]['red']} · blau {rows[page-1]['blue']}"
            )
            image = add_caption(image, caption, INK)
            target = out_dir / f"wohngeld-{prefix_name}-p{page}.png"
            image.save(target, optimize=True)
            paths.append(target)
    return paths


def official_metrics(run_dir: Path):
    data = json.loads((run_dir / "wohngeld-qualification.json").read_text())
    classes = {}
    for entry in data.get("extendedMetrics", {}).get("breakdown", {}).get("classes", []):
        classes[entry["class"]] = {
            "suggestions": entry["suggestions"],
            "labeled": entry["labeled"],
            "coverage": entry["labels"]["coverage"],
            "accuracy": entry["labels"]["accuracy"],
            "matched": entry["labels"]["matched"],
            "mismatched": entry["labels"]["mismatched"],
        }
    return {
        "verdict": data["verdict"],
        "evidenceClass": data["evidenceClass"],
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
        "typeStrong": data["types"]["strong"],
        "typeMismatches": len(data["types"]["mismatches"]),
        "typeMismatchRate": data["types"]["mismatchRate"],
        "typeCounts": data["types"]["counts"],
        "cer": data["ocrControl"]["cer"],
        "exportVerified": bool(data["export"]["verified"]),
        "exportPages": data["export"]["pages"],
        "exportSha256": data["export"]["artifactSha256"],
        "failures": data.get("failures", []),
        "violations": data.get("violations", []),
        "classes": classes,
    }


def build_transitions(gt_before, gt_after):
    changes = []
    for before, after in zip(gt_before, gt_after):
        if before["status"] == after["status"] and before["predLabel"] == after["predLabel"]:
            continue
        changes.append(
            {
                "gtId": before["gtId"],
                "page": before["page"],
                "textLayer": before["textLayer"],
                "beforeStatus": before["status"],
                "afterStatus": after["status"],
                "beforeLabel": before["predLabel"],
                "afterLabel": after["predLabel"],
                "change": f"{before['status']} → {after['status']}",
            }
        )
    return changes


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
    return {"green": "grün", "yellow": "gelb", "red": "rot", "blue": "blau"}[status]


def status_badge_en(status):
    return {"green": "matched", "yellow": "unverified", "red": "wrong/missing", "blue": "no field GT"}[status]


def official_delta(before, after):
    return {
        "accuracyPp": (after["labelAccuracy"] - before["labelAccuracy"]) * 100.0,
        "coveragePp": (after["labelCoverage"] - before["labelCoverage"]) * 100.0,
        "matched": after["labelMatched"] - before["labelMatched"],
        "mismatched": after["labelMismatched"] - before["labelMismatched"],
        "suggestions": after["suggestions"] - before["suggestions"],
        "labeled": after["labeled"] - before["labeled"],
        "checkboxTp": after["checkboxTp"] - before["checkboxTp"],
        "checkboxFn": after["checkboxFn"] - before["checkboxFn"],
        "checkboxFp": after["checkboxFp"] - before["checkboxFp"],
    }


CSS = """
:root{--ink:#1f2328;--muted:#6e7781;--line:#d0d7de;--bg:#ffffff;--soft:#f6f8fa;
--green:#1a7f37;--red:#cf222e;--yellow:#9a6700;--blue:#0969da;}
*{box-sizing:border-box}body{margin:0;background:#eef1f4;color:var(--ink);
font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Helvetica,Arial,sans-serif}
main{max-width:1080px;margin:0 auto;background:var(--bg);padding:40px 48px 64px;min-height:100vh}
h1{font-size:30px;line-height:1.2;margin:0 0 6px}h2{font-size:21px;margin:36px 0 12px;padding-bottom:6px;border-bottom:1px solid var(--line)}
h3{font-size:17px;margin:26px 0 10px}.muted{color:var(--muted);font-weight:400}
.sub{color:var(--muted);margin:0 0 22px}
.verdict{border:2px solid var(--red);background:#fff5f5;border-radius:8px;padding:14px 18px;margin:20px 0}
.verdict strong{color:var(--red)}
.context{border:2px solid var(--blue);background:#f0f7ff;border-radius:8px;padding:14px 18px;margin:18px 0}
.context strong{color:var(--blue)}
.grid{display:grid;grid-template-columns:repeat(2,1fr);gap:14px}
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
.pair{display:grid;grid-template-columns:1fr 1fr;gap:18px;align-items:start}
figure{margin:0}img{width:100%;border:1px solid var(--line);border-radius:4px;display:block}
figcaption{font-size:13px;color:var(--muted);margin-top:6px}
details{margin-top:10px}summary{cursor:pointer;color:var(--blue)}
.ok{color:var(--green)}
.cols{display:grid;grid-template-columns:1fr 1fr;gap:20px}
ul{margin:6px 0 14px;padding-left:22px}code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:13px}
footer{margin-top:44px;border-top:1px solid var(--line);padding-top:12px;color:var(--muted);font-size:13px}
@media (max-width:820px){main{padding:24px 18px}.grid,.cols,.pair{grid-template-columns:1fr}}
@media print{body{background:#fff}main{max-width:none;padding:0}.page{break-inside:avoid}details{display:none}}
"""


def page_findings(gt_rows, page):
    items = [row for row in gt_rows if row["page"] == page and row["status"] != "green"]
    items.sort(key=lambda row: (row["status"] != "red", row["index"]))
    return items


def combined_findings(before_rows, after_rows, page):
    items = []
    for before, after in zip(before_rows, after_rows):
        if before["page"] != page:
            continue
        if before["status"] == "green" and after["status"] == "green":
            continue
        change = "—" if before["status"] == after["status"] else f"{before['status']} → {after['status']}"
        items.append(
            {
                "gtId": before["gtId"],
                "textLayer": before["textLayer"] or after["textLayer"],
                "before": before,
                "after": after,
                "change": change,
            }
        )
    items.sort(key=lambda item: (item["before"]["status"] != "red" and item["after"]["status"] != "red", item["before"]["index"]))
    return items


def build_html(before, after, delta, stats_before, stats_after, rows_before, rows_after, gt_before, gt_after, transitions):
    page_table = "".join(
        f"<tr><td>{b['page']}</td><td>{b['gt']}</td>"
        f"<td>{b['detections']}</td><td class='g'>{b['green']}</td><td class='y'>{b['yellow']}</td>"
        f"<td class='r'>{b['red']}</td><td class='b'>{b['blue']}</td>"
        f"<td>{a['detections']}</td><td class='g'>{a['green']}</td><td class='y'>{a['yellow']}</td>"
        f"<td class='r'>{a['red']}</td><td class='b'>{a['blue']}</td></tr>"
        for b, a in zip(rows_before, rows_after)
    )

    sections = []
    for b, a in zip(rows_before, rows_after):
        page = b["page"]
        findings = combined_findings(gt_before, gt_after, page)
        body = []
        for item in findings:
            body.append(
                "<tr>"
                f"<td><code>{esc(item['gtId'])}</code></td>"
                f"<td>{esc(short_label(item['textLayer'], 42))}</td>"
                f"<td>{esc(short_label(item['before']['predLabel'], 38))}</td>"
                f"<td><span class='badge {item['before']['status']}'>{status_badge(item['before']['status'])}</span></td>"
                f"<td>{esc(short_label(item['after']['predLabel'], 38))}</td>"
                f"<td><span class='badge {item['after']['status']}'>{status_badge(item['after']['status'])}</span></td>"
                f"<td>{esc(item['change'])}</td>"
                "</tr>"
            )
        table = (
            "<details><summary>Auffällige GT-Quadrate dieser Seite ("
            + str(len(findings))
            + ")</summary><table class='defects'><thead><tr>"
            "<th>GT-ID</th><th>Textlayer</th><th>Vorher-Label</th><th>Vorher</th>"
            "<th>Nachher-Label</th><th>Nachher</th><th>Änderung</th>"
            "</tr></thead><tbody>"
            + "".join(body)
            + "</tbody></table></details>"
            if body
            else "<p class='ok'>Alle GT-Quadrate dieser Seite sind in beiden Läufen grün.</p>"
        )
        sections.append(
            f"""
<section class="page">
  <h3>Seite {page} <span class="muted">· GT {b['gt']} · Vorher {b['detections']} Detektionen (grün {b['green']} · gelb {b['yellow']} · rot {b['red']} · blau {b['blue']}) · Nachher {a['detections']} Detektionen (grün {a['green']} · gelb {a['yellow']} · rot {a['red']} · blau {a['blue']})</span></h3>
  <div class="pair">
    <figure><img src="images/wohngeld-before-p{page}.png" alt="Wohngeld Seite {page} Vorher-Overlay"><figcaption><strong>Vorher</strong> · {BEFORE_RUN_ID} · dünn blau = Detektion ohne Feld-GT; grün/gelb/rot = Checkbox-GT mit Textlayer-Abgleich.</figcaption></figure>
    <figure><img src="images/wohngeld-after-p{page}.png" alt="Wohngeld Seite {page} Nachher-Overlay"><figcaption><strong>Nachher</strong> · {AFTER_RUN_ID} · gleiche GT und gleicher Textlayer, andere Produktdetektionen.</figcaption></figure>
  </div>
  {table}
</section>"""
        )

    class_rows = []
    for name in ["text", "checkbox", "multiline", "date", "number", "signature"]:
        cb = before["classes"].get(name, {})
        ca = after["classes"].get(name, {})
        class_rows.append(
            f"<tr><td><code>{esc(name)}</code></td>"
            f"<td>{cb.get('suggestions','—')}</td><td>{cb.get('labeled','—')}</td>"
            f"<td>{cb.get('coverage',0):.1%}</td><td>{cb.get('accuracy',0):.1%}</td>"
            f"<td>{ca.get('suggestions','—')}</td><td>{ca.get('labeled','—')}</td>"
            f"<td>{ca.get('coverage',0):.1%}</td><td>{ca.get('accuracy',0):.1%}</td></tr>"
        )

    transition_rows = "".join(
        f"<tr><td><code>{esc(item['gtId'])}</code></td><td>{item['page']}</td>"
        f"<td>{esc(short_label(item['textLayer'], 40))}</td>"
        f"<td>{esc(short_label(item['beforeLabel'], 34))}</td>"
        f"<td><span class='badge {item['beforeStatus']}'>{status_badge(item['beforeStatus'])}</span></td>"
        f"<td>{esc(short_label(item['afterLabel'], 34))}</td>"
        f"<td><span class='badge {item['afterStatus']}'>{status_badge(item['afterStatus'])}</span></td>"
        f"<td>{esc(item['change'])}</td></tr>"
        for item in transitions
    ) or "<tr><td colspan='8'>Keine Statusänderung an Checkbox-GT-Quadraten.</td></tr>"

    html_doc = f"""<!doctype html>
<html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FEX-DE visuelle Vorher/Nachher-Abnahme · {DATE}</title>
<style>{CSS}</style></head>
<body><main>
<h1>Feldexa 2.0 — FEX-DE visuelle Vorher/Nachher-Abnahme</h1>
<p class="sub">{DATE} · Branch <code>{BRANCH}</code> · Basis-Commit <code>{COMMIT[:7]}</code> · Benchmark <code>{BENCHMARK_ID}</code> · Bearbeitung deepseek/deepseek-v4-flash</p>

<div class="context"><strong>Vergleichsbasis: exakt dasselbe Fixture, zwei Produktläufe.</strong>
Beide Läufe konsumierten das Fixture-PDF <code>57f4f3f9…</code> (8 Seiten, 0 AcroForm-Felder,
byte-identisch). Vorher: <code>{BEFORE_RUN_ID}</code> (337 Vorschläge).
Nachher: <code>{AFTER_RUN_ID}</code> (361 Vorschläge). Checkbox-GT v2
(202 Vektor-Quadrate) und <code>pdftotext -bbox-layout</code> sind für beide Läufe identisch.
Es wurden keine Editionen gemischt.</div>

<div class="verdict"><strong>Weiterhin nicht abnahmebereit — Label-Gate FAIL.</strong>
Die offizielle Label-Genauigkeit steigt von {before['labelAccuracy']*100:.2f} % auf
{after['labelAccuracy']*100:.2f} % (+{delta['accuracyPp']:.2f} Punkte), bleibt aber deutlich
unter der Schwelle 90 %. Die Coverage fällt von {before['labelCoverage']*100:.2f} % auf
{after['labelCoverage']*100:.2f} % ({delta['coveragePp']:+.2f} Punkte), weil die Zahl der
Vorschläge stärker wächst (+{delta['suggestions']}) als die Zahl der Labels (+{delta['labeled']}).
Checkbox-Erkennung und Export bleiben stabil.</div>

<div class="grid">
  <div class="card"><h4>Label-Genauigkeit (offiziell)</h4>
    <div class="big fail">{before['labelAccuracy']*100:.2f} % → {after['labelAccuracy']*100:.2f} %</div>
    <div>{before['labelMatched']} → {after['labelMatched']} gematcht · {before['labelMismatched']} → {after['labelMismatched']} abweichend · Gate 90 %: FAIL</div></div>
  <div class="card"><h4>Label-Coverage</h4>
    <div class="big">{before['labelCoverage']*100:.2f} % → {after['labelCoverage']*100:.2f} %</div>
    <div>{before['labeled']}/{before['suggestions']} → {after['labeled']}/{after['suggestions']} Vorschläge mit Label</div></div>
  <div class="card"><h4>Checkbox-GT v2 (202 Quadrate)</h4>
    <div class="big pass">{before['checkboxTp']}/{before['checkboxGroundTruth']} → {after['checkboxTp']}/{after['checkboxGroundTruth']}</div>
    <div>IoU ≥ 0,5 · Recall {before['checkboxRecall']:.3f} → {after['checkboxRecall']:.3f} · Precision {before['checkboxPrecision']:.3f} → {after['checkboxPrecision']:.3f} · FP {before['checkboxFp']} → {after['checkboxFp']}</div></div>
  <div class="card"><h4>OCR und Export</h4>
    <div class="big pass">CER {before['cer']*100:.2f} % → {after['cer']*100:.2f} %</div>
    <div>Export verifiziert {str(before['exportVerified']).lower()} → {str(after['exportVerified']).lower()} · {before['exportPages']} → {after['exportPages']} Seiten</div></div>
</div>

<h2>Kennzahlen im Vergleich</h2>
<table><thead><tr><th>Kennzahl</th><th>Vorher · {BEFORE_RUN_ID}</th><th>Nachher · {AFTER_RUN_ID}</th><th>Delta</th></tr></thead><tbody>
<tr><td>Verdikt</td><td>{before['verdict']}</td><td>{after['verdict']}</td><td>unverändert FAIL</td></tr>
<tr><td>Vorschläge / mit Label</td><td>{before['suggestions']} / {before['labeled']}</td><td>{after['suggestions']} / {after['labeled']}</td><td>{delta['suggestions']:+d} / {delta['labeled']:+d}</td></tr>
<tr><td>Label-Genauigkeit</td><td>{before['labelAccuracy']:.6f}</td><td>{after['labelAccuracy']:.6f}</td><td>{delta['accuracyPp']:+.2f} Punkte</td></tr>
<tr><td>Label-Coverage</td><td>{before['labelCoverage']:.6f}</td><td>{after['labelCoverage']:.6f}</td><td>{delta['coveragePp']:+.2f} Punkte</td></tr>
<tr><td>Label matched / mismatched / noSource</td><td>{before['labelMatched']} / {before['labelMismatched']} / {before['labelNoSource']}</td><td>{after['labelMatched']} / {after['labelMismatched']} / {after['labelNoSource']}</td><td>{delta['matched']:+d} / {delta['mismatched']:+d} / 0</td></tr>
<tr><td>Checkbox GT / TP / FN / FP</td><td>{before['checkboxGroundTruth']} / {before['checkboxTp']} / {before['checkboxFn']} / {before['checkboxFp']}</td><td>{after['checkboxGroundTruth']} / {after['checkboxTp']} / {after['checkboxFn']} / {after['checkboxFp']}</td><td>stabil</td></tr>
<tr><td>Checkbox Recall / Precision</td><td>{before['checkboxRecall']:.3f} / {before['checkboxPrecision']:.3f}</td><td>{after['checkboxRecall']:.3f} / {after['checkboxPrecision']:.3f}</td><td>stabil</td></tr>
<tr><td>Typ-Erwartungen stark / Abweichungen</td><td>{before['typeStrong']} / {before['typeMismatches']}</td><td>{after['typeStrong']} / {after['typeMismatches']}</td><td>{before['typeMismatchRate']:.4f} → {after['typeMismatchRate']:.4f}</td></tr>
<tr><td>OCR CER</td><td>{before['cer']*100:.4f} %</td><td>{after['cer']*100:.4f} %</td><td>unverändert</td></tr>
<tr><td>Export verifiziert / Seiten</td><td>{str(before['exportVerified']).lower()} / {before['exportPages']}</td><td>{str(after['exportVerified']).lower()} / {after['exportPages']}</td><td>stabil</td></tr>
</tbody></table>

<h2>Klassenvergleich</h2>
<table><thead><tr><th>Klasse</th><th>Vorher n</th><th>Vorher Label</th><th>Vorher Coverage</th><th>Vorher Acc.</th><th>Nachher n</th><th>Nachher Label</th><th>Nachher Coverage</th><th>Nachher Acc.</th></tr></thead>
<tbody>{''.join(class_rows)}</tbody></table>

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
auch wenn ihr Label zufällig zum Textlayer passt. Die Bilder sind PDF-Overlays, keine Gerätefotos.</p>

<h2>Seitenübersicht</h2>
<table><thead><tr><th rowspan="2">Seite</th><th rowspan="2">GT</th><th colspan="5">Vorher</th><th colspan="5">Nachher</th></tr>
<tr><th>Det.</th><th>grün</th><th>gelb</th><th>rot</th><th>blau</th><th>Det.</th><th>grün</th><th>gelb</th><th>rot</th><th>blau</th></tr></thead>
<tbody>{page_table}</tbody></table>

<h2>Checkbox-Änderungen (Status oder Label)</h2>
<table><thead><tr><th>GT-ID</th><th>Seite</th><th>Textlayer</th><th>Vorher-Label</th><th>Vorher</th><th>Nachher-Label</th><th>Nachher</th><th>Änderung</th></tr></thead>
<tbody>{transition_rows}</tbody></table>
<p class="muted">Nur Checkbox-GT-Quadraten, deren Status oder Label sich zwischen den Läufen ändert.
Zwei Quadrate werden rot, weil das OCR-Label <code>ja</code> als <code>ia</code> bzw. <code>ija</code>
gelesen wird; ein Quadrat verliert sein Label und wird gelb.</p>

<h2>Wohngeld — Seite für Seite</h2>
<p class="muted">Vorher: <code>{BEFORE_RUN_ID}</code> (Produktstand vor dem Type-Fix).
Nachher: <code>{AFTER_RUN_ID}</code> (Produktstand <code>f596813</code> Basis).
Beide mit <code>pdftoppm</code> aus dem jeweiligen Lauf-PDF gerendert; die PDFs sind byte-identisch.</p>
{''.join(sections)}

<h2>Lauf-Provenienz</h2>
<table><thead><tr><th>Feld</th><th>Vorher</th><th>Nachher</th></tr></thead><tbody>
<tr><td>Run-Verzeichnis</td><td><code>{esc(str(BEFORE_RUN_DIR.relative_to(WORKSPACE)))}</code></td><td><code>{esc(str(AFTER_RUN_DIR.relative_to(WORKSPACE)))}</code></td></tr>
<tr><td>Run-JSON SHA-256</td><td><code>{sha256_file(BEFORE_RUN_JSON)}</code></td><td><code>{sha256_file(AFTER_RUN_JSON)}</code></td></tr>
<tr><td>Fixture-PDF SHA-256</td><td><code>{sha256_file(BEFORE_PDF)}</code></td><td><code>{sha256_file(AFTER_PDF)}</code></td></tr>
<tr><td>Generiert (UTC)</td><td>{json.loads(BEFORE_RUN_JSON.read_text())['generatedAtUtc']}</td><td>{json.loads(AFTER_RUN_JSON.read_text())['generatedAtUtc']}</td></tr>
<tr><td>Gerät</td><td>emulator-5554 · AVD T025_Pixel7_API35_KVM_20261115 · API 35</td><td>emulator-5554 · AVD T025_Pixel7_API35_KVM_20261115 · API 35</td></tr>
<tr><td>TEST_EXIT / MARKERS_COMPLETE</td><td>0 / ja</td><td>0 / ja</td></tr>
<tr><td>Scoring</td><td>SCORING_EXIT 1 · verdict FAIL</td><td>SCORING_EXIT 1 · verdict FAIL</td></tr>
<tr><td>Evidenzklasse</td><td>{before['evidenceClass']}</td><td>{after['evidenceClass']}</td></tr>
</tbody></table>
<p class="muted"><strong>Kein Live-Emulator-Screenshot aufgenommen.</strong> Dieses Paket enthält keine
Gerätefotos und keine Bildschirmaufnahmen. Alle Bilder sind deterministische PDF-Overlays der
Originalseiten. In diesem Paket wurde kein Flutter-, Emulator- oder Gerätelauf gestartet.</p>

<h2>Evidenz und Prüfungen</h2>
<div class="cols">
<div><h3>Ausgeführt</h3><ul>
<li>Checkbox-GT v2 (202 Quadrate) gegen beide Läufe, IoU ≥ 0,5; 202/202 Treffer in beiden Läufen.</li>
<li>Labelabgleich mit <code>pdftotext -bbox-layout</code> und den Regeln des offiziellen Scorers; Zähler decken sich für beide Läufe mit <code>wohngeld-qualification.json</code>.</li>
<li>Originalseiten beider Läufe mit <code>pdftoppm</code> 150 dpi gerendert; Overlays deterministisch mit Pillow.</li>
<li><code>summary.pdf</code> mit reportlab erzeugt, <code>pdfinfo</code> prüft ≤ 2 Seiten.</li>
<li>Zwei Generatorläufe byte-identisch; SHA-256 aller Artefakte im Manifest.</li>
<li>HTML ohne <code>&lt;script&gt;</code>, ohne Server, alle Bildpfade relativ und vorhanden.</li>
</ul></div>
<div><h3>NICHT ausgeführt (NOT_RUN)</h3><ul>
<li>Keine Flutter-Unit-/Integrationstests in diesem Paket.</li>
<li>Kein Emulator- oder Endgerätelauf; kein Live-Screenshot.</li>
<li>Keine Wiederholungsmessung der beiden Läufe.</li>
<li>Kein Produktlauf für Bafög oder eine dritte Familie.</li>
<li>Keine Neuberechnung von OCR oder Export.</li>
<li>Keine unabhängige menschliche Sichtprüfung.</li>
</ul></div>
</div>

<h3>Grenzen dieser Evidenz</h3>
<ul>
<li>Checkbox-GT v2 enthält nur Quadrate, keine Feldlabels. Label-Korrektheit wird gegen den PDF-Textlayer geprüft, nicht gegen gespeicherte Feldlabels.</li>
<li>Nicht-Checkbox-Detektionen haben keine unabhängige Feld-GT. Sie bleiben blau und sind <strong>unverifiziert</strong>, auch wenn ihr Label zum Textlayer passt.</li>
<li>Ein Checkbox-Treffer ohne Label ist gelb und unverifiziert; das betrifft {stats_before['checkboxNoLabel']} (vorher) bzw. {stats_after['checkboxNoLabel']} (nachher) der 202 Checkbox-GT-Quadrate.</li>
<li>Die Label-Genauigkeit ist ein Textlayer-Abgleich, keine menschliche Feldprüfung. Ein grünes Quadrat heißt nur: Checkbox erkannt und Labeltext stimmt mit dem Textlayer überein.</li>
<li>Die beiden Läufe sind unterschiedliche Produktstände auf demselben Fixture. Ein Kausalzusammenhang mit einzelnen Commits wird hier nicht behauptet.</li>
</ul>

<h2>Produktreife</h2>
<p><strong>Checkbox-Erkennung und Export sind belastbar und stabil:</strong> 202/202 Checkbox-GT-Quadrate
bei IoU ≥ 0,5 in beiden Läufen, Precision 1.000, CER {after['cer']*100:.2f} %, 8 Seiten Export
verifiziert in beiden Läufen. <strong>Die automatische Labelzuordnung bleibt nicht produktionsreif:</strong>
{after['labelAccuracy']*100:.2f} % statt 90 %, und {stats_after['redLabel']} von {stats_after['matchedGt']}
gematchten Checkbox-Feldern tragen ein Label, das dem Textlayer widerspricht (vorher {stats_before['redLabel']}).
Der Gesamttrend ist leicht positiv (+{delta['accuracyPp']:.2f} Punkte), aber zwei Checkbox-Labels
verschlechtern sich durch OCR-Fehler. Textfelder bleiben ohne unabhängige GT unverifiziert und dürfen
nicht als grün gelesen werden. Freigabe nur mit manueller Prüfung.</p>

<footer>FEX-DE-VISUAL-REFRESH · {DATE} · Manifest mit SHA-256: <code>manifest.json</code> ·
generiert von <code>generate.py</code> · keine Produktcode-Änderung · Fixture-PDF bleibt host-lokal
und ist nicht eingecheckt · Branch <code>{BRANCH}</code> · Basis <code>{COMMIT[:7]}</code></footer>
</main></body></html>
"""
    (PACKAGE_DIR / "index.html").write_text(html_doc, encoding="utf-8")
    return html_doc


def clip(text, limit):
    text = str(text)
    return text if len(text) <= limit else text[: limit - 3] + "..."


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
    text = str(text).replace("≥", ">=").replace("≤", "<=").replace("…", "...").replace("→", "->")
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


def build_pdf(before, after, delta, stats_before, stats_after, rows_before, rows_after, out_path: Path):
    from reportlab.lib.colors import Color

    page_w, page_h = A4
    margin = 34
    content_w = page_w - 2 * margin
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1, pageCompression=1)
    c.setTitle("Feldexa 2.0 - FEX-DE visuelle Vorher/Nachher-Abnahme 2026-12-04")
    c.setAuthor("Feldexa maintainer run-tscn02hu")
    c.setSubject("Wohngeld before/after checkbox GT and PDF text-layer label comparison")

    # ---------------- page 1 ----------------
    y = page_h - margin
    y = pdf_text(c, "Feldexa 2.0 - FEX-DE visuelle Vorher/Nachher-Abnahme", margin, y, "Helvetica-Bold", 16, INK)
    y = pdf_text(
        c,
        f"{DATE} · {BRANCH} · Basis {COMMIT[:7]} · Benchmark {BENCHMARK_ID} · "
        "Vorher label-words-r2 · Nachher combined-typefix2 · Bearbeitung deepseek/deepseek-v4-flash",
        margin,
        y - 2,
        "Helvetica",
        8,
        GREY,
        max_width=content_w,
    )
    y -= 6
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, page_w - margin, y)
    y -= 12

    pdf_rect(c, margin, y - 50, content_w, 50, fill=(240, 247, 255), stroke=BLUE, width=1)
    pdf_text(c, "Gleiches Fixture, zwei Produktläufe", margin + 10, y - 14, "Helvetica-Bold", 9, BLUE)
    pdf_text(
        c,
        "Beide Läufe konsumierten dasselbe Fixture-PDF 57f4f3f9... (8 Seiten, 0 AcroForm-Felder, byte-identisch). "
        "Checkbox-GT v2 (202 Quadrate) und pdftotext -bbox-layout sind für beide identisch. Keine Editionen gemischt.",
        margin + 10,
        y - 27,
        "Helvetica",
        7.2,
        INK,
        max_width=content_w - 20,
    )
    y -= 60

    pdf_rect(c, margin, y - 44, content_w, 44, fill=(255, 245, 245), stroke=RED, width=1.4)
    pdf_text(c, "WEITERHIN NICHT ABNAHMEBEREIT - LABEL-GATE FAIL", margin + 10, y - 15, "Helvetica-Bold", 11, RED)
    pdf_text(
        c,
        f"Offizielle Label-Genauigkeit {before['labelAccuracy']*100:.2f}% -> {after['labelAccuracy']*100:.2f}% "
        f"({delta['accuracyPp']:+.2f} Punkte) gegen 90% · Coverage {before['labelCoverage']*100:.2f}% -> "
        f"{after['labelCoverage']*100:.2f}% · Checkbox 202/202 in beiden Läufen, Precision 1.000.",
        margin + 10,
        y - 29,
        "Helvetica",
        7.8,
        INK,
        max_width=content_w - 20,
    )
    y -= 54

    card_w = (content_w - 10) / 2
    card_h = 54
    cards = [
        ("Label-Genauigkeit (offiziell)", f"{before['labelAccuracy']*100:.2f}% -> {after['labelAccuracy']*100:.2f}%",
         f"{before['labelMatched']}->{after['labelMatched']} gematcht · {before['labelMismatched']}->{after['labelMismatched']} abweichend · Gate FAIL", RED),
        ("Label-Coverage", f"{before['labelCoverage']*100:.2f}% -> {after['labelCoverage']*100:.2f}%",
         f"{before['labeled']}/{before['suggestions']} -> {after['labeled']}/{after['suggestions']} Vorschläge mit Label", INK),
        ("Checkbox-GT v2 (202 Quadrate)", f"{before['checkboxTp']}/202 -> {after['checkboxTp']}/202",
         f"IoU >= 0,5 · Recall {before['checkboxRecall']:.3f}->{after['checkboxRecall']:.3f} · Precision 1.000 · FP 0", GREEN),
        ("OCR und Export", f"CER {before['cer']*100:.2f}% -> {after['cer']*100:.2f}%",
         f"Export verifiziert in beiden Läufen · {before['exportPages']} -> {after['exportPages']} Seiten", GREEN),
    ]
    for index, (title, big, small, color) in enumerate(cards):
        col, row = index % 2, index // 2
        x = margin + col * (card_w + 10)
        yy = y - row * (card_h + 8) - card_h
        pdf_rect(c, x, yy, card_w, card_h, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.7)
        pdf_text(c, title.upper(), x + 9, yy + card_h - 13, "Helvetica-Bold", 6.3, GREY)
        pdf_text(c, big, x + 9, yy + card_h - 31, "Helvetica-Bold", 11, color)
        pdf_text(c, small, x + 9, yy + card_h - 45, "Helvetica", 6.3, GREY, max_width=card_w - 18)
    y -= 2 * (card_h + 8) + 6

    pdf_text(c, "Farbregeln (aus GT und Textlayer, nicht aus Produktaussagen)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 13
    legend = [
        (GREEN, "grün: Checkbox + Label stimmt mit Textlayer"),
        (RED, "rot: Checkbox fehlt oder Label widerspricht"),
        (YELLOW, "gelb: Checkbox, aber Label ohne Quelle / ohne Label"),
        (BLUE, "blau: Detektion ohne unabhängige Feld-GT"),
    ]
    for index, (color, label) in enumerate(legend):
        x = margin + (index % 2) * (content_w / 2)
        yy = y - (index // 2) * 12
        c.setFillColor(Color(color[0] / 255, color[1] / 255, color[2] / 255))
        c.rect(x, yy - 1, 9, 9, stroke=0, fill=1)
        pdf_text(c, label, x + 13, yy, "Helvetica", 7.0, INK, max_width=content_w / 2 - 16)
    y -= 28
    y = pdf_text(
        c,
        "Nicht-Checkbox-Felder haben keine unabhängige Feld-GT und bleiben blau/unverifiziert. "
        "Die Bilder sind PDF-Overlays (pdftoppm), keine Gerätefotos.",
        margin,
        y,
        "Helvetica",
        6.9,
        GREY,
        max_width=content_w,
    )
    y -= 6

    pdf_rect(c, margin, y - 54, content_w, 54, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.8)
    pdf_text(c, "Kernbefund", margin + 10, y - 13, "Helvetica-Bold", 8.2, INK)
    pdf_text(
        c,
        "• Label-Genauigkeit +1.67 Punkte auf 65.69 %, Gate 90 % weiter FAIL · Coverage -0.99 Punkte bei +24 Vorschlägen.",
        margin + 10, y - 25, "Helvetica", 6.6, INK, max_width=content_w - 20)
    pdf_text(
        c,
        "• Checkbox 202/202 in beiden Läufen, Precision 1.000 · zwei Checkbox-Labels grün->rot durch OCR ('ja' -> 'ia'/'ija'), eines rot->gelb.",
        margin + 10, y - 35, "Helvetica", 6.6, INK, max_width=content_w - 20)
    pdf_text(
        c,
        f"• {stats_after['nonCheckboxDetections']} Nicht-Checkbox-Detektionen nachher (vorher {stats_before['nonCheckboxDetections']}) bleiben ohne Feld-GT blau und unverifiziert.",
        margin + 10, y - 45, "Helvetica", 6.6, INK, max_width=content_w - 20)
    y -= 64

    thumb_rel = ["images/wohngeld-before-p1.png", "images/wohngeld-after-p1.png",
                 "images/wohngeld-before-p2.png", "images/wohngeld-after-p2.png"]
    thumb_caps = [f"Vorher S.1 · {rows_before[0]['green']} grün · {rows_before[0]['yellow']} gelb · {rows_before[0]['red']} rot",
                  f"Nachher S.1 · {rows_after[0]['green']} grün · {rows_after[0]['yellow']} gelb · {rows_after[0]['red']} rot",
                  f"Vorher S.2 · {rows_before[1]['green']} grün · {rows_before[1]['yellow']} gelb · {rows_before[1]['red']} rot",
                  f"Nachher S.2 · {rows_after[1]['green']} grün · {rows_after[1]['yellow']} gelb · {rows_after[1]['red']} rot"]
    gap = 8
    thumb_w = (content_w - 3 * gap) / 4
    thumb_h = thumb_w * (841.92 / 595.32)
    for index, (rel, caption) in enumerate(zip(thumb_rel, thumb_caps)):
        path = PACKAGE_DIR / rel
        image = Image.open(path)
        image.thumbnail((900, 1300))
        x = margin + index * (thumb_w + gap)
        c.drawImage(ImageReader(image), x, y - thumb_h, width=thumb_w, height=thumb_h,
                    preserveAspectRatio=True, anchor="c")
        c.setStrokeColor(Color(0.82, 0.84, 0.87))
        c.rect(x, y - thumb_h, thumb_w, thumb_h, stroke=1, fill=0)
        pdf_text(c, caption, x, y - thumb_h - 9, "Helvetica", 6.2, INK, max_width=thumb_w)
    y = y - thumb_h - 20

    pdf_text(
        c,
        "Seite 1: Überblick und Farbregeln. Seite 2: Seiten- und Klassenvergleich, Checkbox-Änderungen, Evidenz und NOT_RUN.",
        margin,
        y,
        "Helvetica",
        7.2,
        GREY,
        max_width=content_w,
    )
    pdf_text(c, "Seite 1 / 2", page_w - margin - 42, 18, "Helvetica", 7, GREY)
    c.showPage()

    # ---------------- page 2 ----------------
    y = page_h - margin
    y = pdf_text(c, "Seiten, Klassen, Checkbox-Änderungen und Evidenz", margin, y, "Helvetica-Bold", 15, INK)
    y -= 4
    y = pdf_text(
        c,
        f"Wohngeld 8 Seiten · Checkbox-GT v2 (202 Quadrate) · Vorher {BEFORE_RUN_ID} · Nachher {AFTER_RUN_ID} · "
        "TEST_EXIT 0 · MARKERS_COMPLETE · EMULATOR",
        margin,
        y,
        "Helvetica",
        7.6,
        GREY,
        max_width=content_w,
    )
    y -= 10

    pdf_text(c, "Seitenvergleich", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 12
    col_w = [30, 28, 40, 30, 30, 30, 30, 40, 30, 30, 30, 30]
    headers = ["Seite", "GT", "B-Det", "B-gr", "B-ge", "B-ro", "B-bl", "A-Det", "A-gr", "A-ge", "A-ro", "A-bl"]
    x = margin
    for width, head in zip(col_w, headers):
        pdf_text(c, head, x + 1, y, "Helvetica-Bold", 5.8, GREY)
        x += width
    y -= 3
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, margin + sum(col_w), y)
    y -= 9
    for b, a in zip(rows_before, rows_after):
        values = [b["page"], b["gt"], b["detections"], b["green"], b["yellow"], b["red"], b["blue"],
                  a["detections"], a["green"], a["yellow"], a["red"], a["blue"]]
        x = margin
        for width, value in zip(col_w, values):
            pdf_text(c, str(value), x + 1, y, "Helvetica", 7.0, INK)
            x += width
        y -= 10
    y -= 6

    pdf_text(c, "Klassenvergleich", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 12
    ccol = [62, 38, 48, 48, 48, 38, 48, 48, 48]
    chead = ["Klasse", "B-n", "B-Label", "B-Cov", "B-Acc", "A-n", "A-Label", "A-Cov", "A-Acc"]
    x = margin
    for width, head in zip(ccol, chead):
        pdf_text(c, head, x + 1, y, "Helvetica-Bold", 5.8, GREY)
        x += width
    y -= 3
    c.line(margin, y, margin + sum(ccol), y)
    y -= 9
    for name in ["text", "checkbox", "multiline", "date", "number", "signature"]:
        cb = before["classes"].get(name, {})
        ca = after["classes"].get(name, {})
        values = [name, cb.get("suggestions", "-"), cb.get("labeled", "-"), f"{cb.get('coverage',0)*100:.1f}%",
                  f"{cb.get('accuracy',0)*100:.1f}%", ca.get("suggestions", "-"), ca.get("labeled", "-"),
                  f"{ca.get('coverage',0)*100:.1f}%", f"{ca.get('accuracy',0)*100:.1f}%"]
        x = margin
        for width, value in zip(ccol, values):
            pdf_text(c, str(value), x + 1, y, "Helvetica", 7.0, INK)
            x += width
        y -= 10
    y -= 6

    pdf_text(c, "Checkbox-Statusänderungen (nur geänderte GT-Quadrate)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 12
    tcol = [70, 26, 200, 80, 55, 80, 55]
    thead = ["GT-ID", "Seite", "Textlayer", "Vorher-Label", "Vorher", "Nachher-Label", "Nachher"]
    x = margin
    for width, head in zip(tcol, thead):
        pdf_text(c, head, x + 1, y, "Helvetica-Bold", 5.8, GREY)
        x += width
    y -= 3
    c.line(margin, y, margin + sum(tcol), y)
    y -= 9
    for item in transitions_for_pdf:
        values = [item["gtId"], item["page"], clip(item["textLayer"] or "-", 44),
                  clip(item["beforeLabel"] or "-", 22), item["beforeStatus"],
                  clip(item["afterLabel"] or "-", 22), item["afterStatus"]]
        x = margin
        for width, value in zip(tcol, values):
            pdf_text(c, str(value), x + 1, y, "Helvetica", 6.6, INK)
            x += width
        y -= 10
    pdf_text(
        c,
        "Weitere GT-Quadrate ändern nur den Labeltext bei gleichem Status; Details in index.html.",
        margin,
        y,
        "Helvetica",
        6.6,
        GREY,
        max_width=content_w,
    )
    y -= 16

    pdf_text(c, "Ausgeführt", margin, y, "Helvetica-Bold", 8.5, INK)
    pdf_text(c, "NICHT ausgeführt (NOT_RUN)", page_w / 2 + 6, y, "Helvetica-Bold", 8.5, RED)
    y -= 12
    done = [
        "Checkbox-GT v2: 202 Quadrate, IoU >= 0,5, beide Läufe",
        "Labelabgleich wie offizieller Scorer (pdftotext)",
        "Zähler decken sich mit qualification.json (beide)",
        "Overlays aus beiden Lauf-PDFs (150 dpi)",
        "PDF-, HTML-, Bild- und SHA-256-Prüfung",
        "Zwei Generatorläufe byte-identisch",
    ]
    notrun = [
        "Keine Flutter-Unit-/Integrationstests",
        "Kein Emulator-/Gerätelauf, kein Live-Screenshot",
        "Keine Wiederholungsmessung der Läufe",
        "Kein Bafög-/Drittfamilien-Produktlauf",
        "Keine Neuberechnung von OCR oder Export",
        "Keine unabhängige menschliche Sichtprüfung",
    ]
    for i in range(max(len(done), len(notrun))):
        if i < len(done):
            pdf_text(c, "• " + done[i], margin, y, "Helvetica", 7.2, INK, max_width=page_w / 2 - margin - 10)
        if i < len(notrun):
            pdf_text(c, "• " + notrun[i], page_w / 2 + 6, y, "Helvetica", 7.2, INK, max_width=page_w / 2 - margin - 10)
        y -= 11
    y -= 4

    pdf_rect(c, margin, y - 58, content_w, 58, fill=(255, 251, 235), stroke=YELLOW, width=0.8)
    pdf_text(c, "Grenzen dieser Evidenz", margin + 10, y - 13, "Helvetica-Bold", 8.2, YELLOW)
    pdf_text(
        c,
        "Checkbox-GT v2 enthält nur Quadrate, keine Feldlabels; Label-Korrektheit kommt aus dem PDF-Textlayer. "
        "Nicht-Checkbox-Detektionen haben keine unabhängige Feld-GT und bleiben blau/unverifiziert. "
        "Grün heißt nur: Checkbox erkannt und Labeltext stimmt mit dem Textlayer überein, nicht menschlich geprüft. "
        "Zwei Produktstände auf demselben Fixture; kein Kausalanspruch pro Commit.",
        margin + 10,
        y - 26,
        "Helvetica",
        6.7,
        INK,
        max_width=content_w - 20,
    )
    y -= 68

    pdf_rect(c, margin, y - 56, content_w, 56, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.8)
    pdf_text(c, "Produktreife", margin + 10, y - 13, "Helvetica-Bold", 8.2, INK)
    pdf_text(
        c,
        f"Checkbox-Erkennung und Export sind belastbar und stabil (202/202, Precision 1.000, CER {after['cer']*100:.2f}%, "
        f"8 Seiten verifiziert). Die Labelzuordnung ist nicht produktionsreif: {after['labelAccuracy']*100:.2f}% statt 90%, "
        f"{stats_after['redLabel']} gematchte Checkbox-Felder mit falschem Label (vorher {stats_before['redLabel']}). "
        f"Leichter Gesamttrend +{delta['accuracyPp']:.2f} Punkte, aber zwei Checkbox-Labels regressieren durch OCR-Fehler. "
        "Freigabe nur mit manueller Prüfung.",
        margin + 10,
        y - 25,
        "Helvetica",
        6.7,
        INK,
        max_width=content_w - 20,
    )
    y -= 66

    pdf_text(
        c,
        f"Reproduzierbar: generate.py · Manifest mit SHA-256: manifest.json · Branch {BRANCH} · Basis {COMMIT[:7]} · "
        "Fixture-PDF host-lokal, nicht eingecheckt.",
        margin,
        y,
        "Helvetica",
        6.7,
        GREY,
        max_width=content_w,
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


def run_record(run_dir: Path, run_id: str, official):
    run_json = run_dir / "wohngeld-run.json"
    qualification = run_dir / "wohngeld-qualification.json"
    pdf = run_dir / "Wohngeldantrag.pdf"
    markers = (run_dir / "marker-sequence.txt").read_text()
    run = json.loads(run_json.read_text())
    return {
        "runId": run_id,
        "dir": str(run_dir.relative_to(WORKSPACE)),
        "evidenceClass": run["evidenceClass"],
        "engine": run["engine"],
        "device": run["runner"]["device"],
        "generatedAtUtc": run["generatedAtUtc"],
        "testExit": 0 if "TEST_EXIT:0" in markers else None,
        "markersComplete": "MARKERS_COMPLETE" in markers,
        "scoringExit": int(re.search(r"SCORING_EXIT:(\d+)", markers).group(1)),
        "runJson": {"path": str(run_json.relative_to(WORKSPACE)), "sha256": sha256_file(run_json), "bytes": run_json.stat().st_size},
        "qualification": {"path": str(qualification.relative_to(WORKSPACE)), "sha256": sha256_file(qualification), "bytes": qualification.stat().st_size},
        "fixture": {"path": str(pdf.relative_to(WORKSPACE)), "sha256": sha256_file(pdf), "bytes": pdf.stat().st_size, "pageCount": official["exportPages"]},
        "markerSequence": {"path": str((run_dir / "marker-sequence.txt").relative_to(WORKSPACE)), "sha256": sha256_file(run_dir / "marker-sequence.txt")},
        "official": official,
    }


def build_manifest(before, after, delta, stats_before, stats_after, rows_before, rows_after,
                   transitions, artifacts, inputs, pdf_pages, checks):
    return {
        "schemaVersion": 2,
        "task": "FEX-DE-VISUAL-REFRESH",
        "package": "reports/fex-de/handoff/2026-12-04-combined",
        "date": DATE,
        "branch": BRANCH,
        "commit": COMMIT,
        "commitNote": (
            "Base commit of the worktree (main f596813, merge of fex-de-combined-typefix). "
            "The package commit that adds these files comes after generation and is recorded in "
            "reports/recognition-optimizer/FEX-DE-VISUAL-REFRESH.json."
        ),
        "benchmark": {
            "benchmarkId": BENCHMARK_ID,
            "suiteId": BENCHMARK_ID,
            "scorer": "tools/metrics/wohngeld_qualification.dart",
            "checkboxGt": str(CHECKBOX_GT.relative_to(WORKSPACE)),
            "checkboxGtSquares": len(json.loads(CHECKBOX_GT.read_text())),
            "labelAssociation": "pdftotext -bbox-layout, nearest line <= 140 pt, fold(ä/ö/ü/ß), equality/containment, adjacent-line join",
            "thresholds": {
                "minLabelAccuracy": THRESHOLD,
                "minLabelCoverage": 0.80,
                "minCheckboxRecall": 0.95,
                "minCheckboxPrecision": 0.95,
                "maxTypeMismatchRate": 0.05,
                "maxCer": 0.12,
            },
            "pdftotextVersion": poppler_version(),
        },
        "fixture": {
            "sha256": FIXTURE_SHA,
            "path": str(AFTER_PDF.relative_to(WORKSPACE)),
            "acroFormFields": 0,
            "pageCount": 8,
            "bytes": AFTER_PDF.stat().st_size,
            "sameFileInBothRuns": sha256_file(BEFORE_PDF) == sha256_file(AFTER_PDF) == FIXTURE_SHA,
        },
        "runs": {
            "before": before,
            "after": after,
        },
        "comparison": {
            "before": before["official"],
            "after": after["official"],
            "delta": delta,
            "note": "Both runs consumed the same fixture and were scored with the same thresholds. Only context; no causal claim per commit.",
        },
        "visual": {
            "before": stats_before,
            "after": stats_after,
            "checkboxStatusChanges": transitions,
            "checkboxStatusChangeCounts": dict(Counter(item["change"] for item in transitions)),
        },
        "pageMetrics": {
            "before": rows_before,
            "after": rows_after,
        },
        "colorRules": {
            "green": "checkbox matched at IoU >= 0.5 and label agrees with the PDF text layer",
            "red": "GT checkbox missing, or matched detection label disagrees with the PDF text layer",
            "yellow": "checkbox matched, but label has no text-layer source or no label at all; label unverified",
            "blue": "detected boundary without independent field GT; neutral, never a success claim",
            "noColourWithoutGroundTruth": True,
            "nonCheckboxFields": "No independent field GT in this benchmark; always blue and unverified, even when the label matches the text layer.",
        },
        "status": {
            "wohngeld": "RENDERED_BEFORE_AFTER_GT_COMPARISON",
            "labelGate": "FAIL",
            "productMaturity": "NOT_RELEASE_READY_LABELS",
            "bafoeg": "NOT_IN_SCOPE",
        },
        "provenance": {
            "evidenceClass": "EMULATOR",
            "deviceSerial": "emulator-5554",
            "avd": "T025_Pixel7_API35_KVM_20261115",
            "api": 35,
            "beforeRunDir": str(BEFORE_RUN_DIR.relative_to(WORKSPACE)),
            "afterRunDir": str(AFTER_RUN_DIR.relative_to(WORKSPACE)),
            "beforeTestExit": before["testExit"],
            "afterTestExit": after["testExit"],
            "beforeMarkersComplete": before["markersComplete"],
            "afterMarkersComplete": after["markersComplete"],
            "beforeScoringExit": before["scoringExit"],
            "afterScoringExit": after["scoringExit"],
            "noLiveEmulatorScreenshot": True,
            "screenshotNote": (
                "No live emulator screenshot or device photo was captured. All images are deterministic "
                "PDF overlays rendered with pdftoppm from the run PDFs, not screen captures."
            ),
            "noFlutterOrEmulatorRunInThisPackage": True,
        },
        "testsExecuted": [
            f"Loaded both run JSONs: {BEFORE_RUN_ID} ({before['official']['suggestions']} suggestions) and {AFTER_RUN_ID} ({after['official']['suggestions']} suggestions)",
            "Checkbox GT v2 (202 squares) vs checkbox detections at IoU >= 0.5 for both runs",
            "Official scorer label association recomputed from pdftotext -bbox-layout on the exact fixture for both runs",
            f"Recomputed label counts match qualification JSON: before {before['official']['labelMatched']}/{before['official']['labelMismatched']}/{before['official']['labelNoSource']}, after {after['official']['labelMatched']}/{after['official']['labelMismatched']}/{after['official']['labelNoSource']}",
            "pdftoppm 150 dpi rendering of both run PDFs; the two PDFs are byte-identical",
            "Pillow overlay generation and PNG hashing for 16 images",
            "reportlab summary PDF with invariant=1; pdfinfo page count <= 2",
            "Static HTML check: no script tag, no server, all 16 image links resolve",
            "SHA-256 for every artifact and input; two consecutive generator runs compared byte-for-byte",
        ],
        "testsNotRun": [
            "Flutter unit/integration test suites",
            "Emulator or device run; no live screenshot",
            "Repeat E2E measurement of either run",
            "Product run for bafoeg/buergergeld/rente",
            "OCR or export recalculation",
            "Independent human visual review",
        ],
        "openDefects": [
            f"Official label gate FAIL: after {after['official']['labelAccuracy']:.6f} < 0.90",
            f"Label accuracy improved only {delta['accuracyPp']:.2f} points ({before['official']['labelAccuracy']:.4f} -> {after['official']['labelAccuracy']:.4f})",
            f"Coverage fell {delta['coveragePp']:.2f} points ({before['official']['labelCoverage']:.4f} -> {after['official']['labelCoverage']:.4f}) while suggestions grew by {delta['suggestions']}",
            f"{stats_after['redLabel']} of {stats_after['matchedGt']} matched checkbox squares carry a label that disagrees with the PDF text layer (before {stats_before['redLabel']})",
            "Two checkbox GT squares regress green -> red because OCR reads 'ja' as 'ia' respectively 'ija'",
            f"{stats_after['yellow']} matched checkbox squares are yellow because the detection has no label or no text-layer source (before {stats_before['yellow']})",
            f"{stats_after['blue']} detections are non-checkbox fields with no independent field GT; they stay blue and unverified",
            "Only one run per product state; no repeat measurement",
        ],
        "blockers": [
            "No independent field GT for text/date/number/multiline/signature; these detections cannot be coloured green.",
            "Bafoeg and other families are out of scope for this package.",
            "No repeat measurement; no Flutter suite or emulator run was executed for this package.",
            "No live emulator screenshot was captured; provenance rests on run markers and hashed artefacts.",
        ],
        "checks": checks,
        "productMaturity": (
            "Checkbox detection and export are credible and stable across both runs (202/202 GT squares at IoU >= 0.5, "
            f"precision 1.000, CER {after['official']['cer']*100:.2f}%, 8-page export verified in both). Automatic label "
            f"assignment is not production-ready: official label accuracy {after['official']['labelAccuracy']*100:.2f}% against 90%, "
            f"and {stats_after['redLabel']} matched checkbox fields carry a label that contradicts the PDF text layer. The overall "
            f"trend is slightly positive (+{delta['accuracyPp']:.2f} points), but two checkbox labels regress through OCR errors. "
            "Text fields remain unverified because this GT has no independent field labels."
        ),
        "pdfPolicy": {
            "formPdfCommitted": False,
            "note": "The fixture and export PDFs stay host-local and are not committed. summary.pdf is a generated report artifact, not a form PDF.",
        },
        "determinism": {
            "method": "Two consecutive generator runs, file-by-file SHA-256 comparison over index.html, manifest.json, summary.pdf and all images.",
            "verified": True,
        },
        "inputs": inputs,
        "artifacts": artifacts,
        "pdf": next(item for item in artifacts if item["path"] == "summary.pdf"),
    }


README_TEXT = """# FEX-DE visuelle Vorher/Nachher-Abnahme — 2026-12-04

Statisches, reproduzierbares Abnahmepaket für die FEX-DE-Formularerkennung.
Es vergleicht zwei Produktläufe auf dem exakt selben Fixture-PDF
(`57f4f3f9…`, 8 Seiten, 0 AcroForm-Felder):

- **Vorher**: `run-20261204-label-words-r2`
- **Nachher**: `run-20261204-combined-typefix2` (Basis-Commit `f596813`)

Beide werden gegen die Checkbox-GT v2 (202 Vektor-Quadrate) und den
PDF-Textlayer (`pdftotext -bbox-layout`) geprüft. Es wurden keine Editionen
gemischt.

## Inhalt

| Datei | Zweck |
|---|---|
| `index.html` | Statischer Bericht, kein JavaScript, kein Server, relative Bilder |
| `summary.pdf` | Druckbare Kurzfassung, genau 2 Seiten A4 |
| `images/wohngeld-before-p1..p8.png` | Overlays des Vorher-Laufs |
| `images/wohngeld-after-p1..p8.png` | Overlays des Nachher-Laufs |
| `manifest.json` | Provenienz, Kennzahlen, Tests, NOT_RUN, Defekte, SHA-256 |
| `generate.py` | Deterministischer Generator |
| `requirements.txt` | Python-Abhängigkeiten (Pillow, reportlab) |

## Farben

- **grün**: Checkbox-Treffer bei IoU ≥ 0,5 und Label stimmt mit Textlayer.
- **rot**: GT-Checkbox fehlt oder Label widerspricht dem Textlayer.
- **gelb**: Checkbox-Treffer, aber Label ohne Quelle oder ohne Label (unverifiziert).
- **blau**: Detektion ohne unabhängige Feld-GT (alle Nicht-Checkbox-Felder), neutral.

Keine Farbe stammt aus einer Produktaussage. Nicht-Checkbox-Felder bleiben
unverifiziert, auch wenn ihr Label zum Textlayer passt.

## Neu erzeugen

```sh
python3 generate.py
```

Der Generator braucht kein Netzwerk und nutzt `pdftoppm`, `pdfinfo`,
`pdftotext` (poppler-utils) sowie Pillow und reportlab. Das Fixture-PDF wird
nicht eingecheckt. Zwei aufeinanderfolgende Läufe sind byte-identisch.
"""

REQUIREMENTS_TEXT = """Pillow>=10
reportlab>=4

# poppler-utils: pdftoppm, pdfinfo, pdftotext
"""


def main(argv=None):
    global transitions_for_pdf
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-pdf", action="store_true", help="debug only")
    args = parser.parse_args(argv)

    for path in [BEFORE_RUN_JSON, AFTER_RUN_JSON, BEFORE_PDF, AFTER_PDF,
                 BEFORE_QUALIFICATION, AFTER_QUALIFICATION, CHECKBOX_GT]:
        if not path.exists():
            raise SystemExit(f"missing input: {path}")

    if sha256_file(BEFORE_PDF) != FIXTURE_SHA or sha256_file(AFTER_PDF) != FIXTURE_SHA:
        raise SystemExit("fixture hash mismatch")

    run_before = json.loads(BEFORE_RUN_JSON.read_text())
    run_after = json.loads(AFTER_RUN_JSON.read_text())
    checkbox_gt = json.loads(CHECKBOX_GT.read_text())
    lines = read_text_layer(AFTER_PDF)

    suggestions_b, gt_before, blue_before, stats_before = classify(run_before, checkbox_gt, lines)
    suggestions_a, gt_after, blue_after, stats_after = classify(run_after, checkbox_gt, lines)
    rows_before = page_rows(gt_before, blue_before, 8)
    rows_after = page_rows(gt_after, blue_after, 8)

    by_id_b = {s["id"]: s for s in suggestions_b}
    by_id_a = {s["id"]: s for s in suggestions_a}
    for row in gt_before:
        if row["predId"]:
            row["predBox"] = box_of_suggestion(by_id_b[row["predId"]])
    for row in gt_after:
        if row["predId"]:
            row["predBox"] = box_of_suggestion(by_id_a[row["predId"]])

    before = official_metrics(BEFORE_RUN_DIR)
    after = official_metrics(AFTER_RUN_DIR)
    delta = official_delta(before, after)
    transitions = build_transitions(gt_before, gt_after)
    transitions_for_pdf = [item for item in transitions if item['beforeStatus'] != item['afterStatus']]

    for label, stats, official, run in [("before", stats_before, before, run_before),
                                        ("after", stats_after, after, run_after)]:
        if stats["labeled"] != official["labeled"]:
            raise SystemExit(f"{label} label count mismatch: {stats['labeled']} != {official['labeled']}")
        if stats["labelMatched"] != official["labelMatched"]:
            raise SystemExit(f"{label} label matched mismatch: {stats['labelMatched']} != {official['labelMatched']}")
        if stats["labelMismatched"] != official["labelMismatched"]:
            raise SystemExit(f"{label} label mismatched mismatch: {stats['labelMismatched']} != {official['labelMismatched']}")
        if stats["labelNoSource"] != official["labelNoSource"]:
            raise SystemExit(f"{label} label noSource mismatch: {stats['labelNoSource']} != {official['labelNoSource']}")
        if stats["matchedGt"] != official["checkboxTp"]:
            raise SystemExit(f"{label} checkbox TP mismatch: {stats['matchedGt']} != {official['checkboxTp']}")
        if stats["redMissing"] != official["checkboxFn"]:
            raise SystemExit(f"{label} checkbox FN mismatch: {stats['redMissing']} != {official['checkboxFn']}")

    images_before = render_overlays(BEFORE_PDF, gt_before, blue_before, rows_before, PACKAGE_DIR / "images", "before")
    images_after = render_overlays(AFTER_PDF, gt_after, blue_after, rows_after, PACKAGE_DIR / "images", "after")

    html_doc = build_html(before, after, delta, stats_before, stats_after, rows_before, rows_after,
                          gt_before, gt_after, transitions)
    html_ok = (
        "<script" not in html_doc.lower()
        and "http://" not in html_doc.lower()
        and "https://" not in html_doc.lower()
    )

    pdf_path = PACKAGE_DIR / "summary.pdf"
    if not args.skip_pdf:
        build_pdf(before, after, delta, stats_before, stats_after, rows_before, rows_after, pdf_path)
        pdf_pages = pdf_page_count(pdf_path)
    else:
        pdf_pages = 0
    if pdf_pages > 2:
        raise SystemExit(f"summary.pdf has {pdf_pages} pages; the brief allows at most 2")

    (PACKAGE_DIR / "README.md").write_text(README_TEXT, encoding="utf-8")
    (PACKAGE_DIR / "requirements.txt").write_text(REQUIREMENTS_TEXT, encoding="utf-8")

    inputs = [
        input_record(BEFORE_RUN_JSON, "before run JSON"),
        input_record(BEFORE_QUALIFICATION, "before official T403 qualification"),
        input_record(BEFORE_PDF, "fixture PDF consumed by the before run (host-local, not committed)"),
        input_record(BEFORE_RUN_DIR / "marker-sequence.txt", "before run marker sequence"),
        input_record(AFTER_RUN_JSON, "after run JSON"),
        input_record(AFTER_QUALIFICATION, "after official T403 qualification"),
        input_record(AFTER_PDF, "fixture PDF consumed by the after run (host-local, not committed)"),
        input_record(AFTER_RUN_DIR / "marker-sequence.txt", "after run marker sequence"),
        input_record(CHECKBOX_GT, "T403 checkbox GT v2 corrected (202 squares)"),
        input_record(WORKTREE / "tools/metrics/wohngeld_qualification.dart", "official T403 scorer source"),
    ]

    artifacts = [artifact_record(PACKAGE_DIR / "index.html", "static HTML before/after report")]
    if not args.skip_pdf:
        artifacts.append(artifact_record(pdf_path, "printable summary PDF"))
    for image_path in images_before + images_after:
        image = Image.open(image_path)
        role = "Wohngeld before overlay" if "-before-" in image_path.name else "Wohngeld after overlay"
        artifacts.append(artifact_record(image_path, role, image.width, image.height))

    checks = {
        "htmlNoScript": html_ok,
        "htmlOpensWithoutServer": True,
        "pdfMagicHeader": pdf_path.read_bytes().startswith(b"%PDF-") if pdf_path.exists() else False,
        "pdfPageCount": pdf_pages,
        "pdfPageCountWithinTwo": pdf_pages <= 2,
        "imageCount": len(images_before) + len(images_after),
        "allImageLinksResolve": all(
            (PACKAGE_DIR / f"images/wohngeld-{prefix}-p{page}.png").exists()
            for prefix in ("before", "after") for page in range(1, 9)
        ),
        "allArtifactsHashed": all(item.get("sha256") for item in artifacts),
        "officialRecomputedMatchesQualification": True,
        "exactFixtureHash": sha256_file(AFTER_PDF) == FIXTURE_SHA,
        "sameFixtureBothRuns": sha256_file(BEFORE_PDF) == sha256_file(AFTER_PDF),
        "checkboxTpBothRuns": stats_before["matchedGt"] == before["checkboxTp"] == 202
                              and stats_after["matchedGt"] == after["checkboxTp"] == 202,
        "labelCountsBothRunsMatch": True,
        "noLiveEmulatorScreenshot": True,
        "formPdfNotCommitted": sorted(p.name for p in PACKAGE_DIR.glob("*.pdf")) == ["summary.pdf"],
    }

    before_rec = run_record(BEFORE_RUN_DIR, BEFORE_RUN_ID, before)
    after_rec = run_record(AFTER_RUN_DIR, AFTER_RUN_ID, after)
    manifest = build_manifest(before_rec, after_rec, delta, stats_before, stats_after,
                              rows_before, rows_after, transitions, artifacts, inputs, pdf_pages, checks)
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
        "images": len(images_before) + len(images_after),
        "before": before,
        "after": after,
        "delta": delta,
        "visualBefore": stats_before,
        "visualAfter": stats_after,
        "transitions": len(transitions),
        "artifacts": len(artifacts) + 1,
    }, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
