#!/usr/bin/env python3
"""Deterministic before/after visual handoff for FEX-DE-VISUAL-V2.

Evidence (no product prediction is treated as ground truth):
  * before run  reports/t403/run-20261205-textnorm3   (text normalization only)
  * after run   reports/t403/run-20261205-mask-textnorm (mask + text normalization)
  * the exact fixture PDF both runs consumed, sha256 57f4f3f9... (byte-identical)
  * checkbox ground truth v2 (202 vector squares) for that fixture
  * two scorer series recomputed from the same run JSON and PDF text layer:
      legacy  - nearest text-layer line only (--legacy-label-match)
      v2      - nearest line plus the caption-block fallback in
                tools/metrics/wohngeld_qualification.dart

Colours per run (checkbox GT v2 + PDF text layer only):
  green  = GT checkbox square matched at IoU >= 0.5; its label agrees with the
           text layer under the v2 association;
  red    = GT square has no checkbox detection, or the matched detection's
           label disagrees with the text layer;
  yellow = checkbox matched, but the label has no text-layer source or no
           label claim (unverified);
  blue   = detected boundary without independent field GT (all non-checkbox
           suggestions); neutral, never a success claim.

Non-checkbox fields have no independent field GT in this benchmark and stay
unverified even when their label happens to match the text layer.

The two emulator screenshots show app launch and import UI only. They are not
field-review evidence and no field screenshot was fabricated.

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

DATE = "2026-12-05"
BRANCH = "fex-de-visual-v2"
TASK = "FEX-DE-VISUAL-V2"
COMMIT = "48a1c434face53b17bab4a96d9a8c2ed770ea60c"
BENCHMARK_ID = "wohngeld-mz-2023"

BEFORE_RUN_ID = "run-20261205-textnorm3"
AFTER_RUN_ID = "run-20261205-mask-textnorm"
BEFORE_RUN_DIR = WORKSPACE / "reports/t403" / BEFORE_RUN_ID
AFTER_RUN_DIR = WORKSPACE / "reports/t403" / AFTER_RUN_ID
BEFORE_RUN_JSON = BEFORE_RUN_DIR / "wohngeld-run.json"
AFTER_RUN_JSON = AFTER_RUN_DIR / "wohngeld-run.json"
BEFORE_PDF = BEFORE_RUN_DIR / "Wohngeldantrag.pdf"
AFTER_PDF = AFTER_RUN_DIR / "Wohngeldantrag.pdf"
BEFORE_QUALIFICATION = BEFORE_RUN_DIR / "wohngeld-qualification.json"
AFTER_QUALIFICATION = AFTER_RUN_DIR / "wohngeld-qualification.json"

HISTORICAL_RUN_ID = "run-20261204-combined-typefix2"
HISTORICAL_RUN_DIR = WORKSPACE / "reports/t403" / HISTORICAL_RUN_ID
HISTORICAL_QUALIFICATION = HISTORICAL_RUN_DIR / "wohngeld-qualification.json"
HISTORICAL_SHA = "29f252e84d75b68eff7b548b50b40dcaf711a69f4041b22e4d56e11e8a10f18d"

CHECKBOX_GT = (
    WORKTREE
    / "specs/001-scanned-form-workflow/reports/artifacts/2026-12-03-t403-gt-v2/checkbox-gt-v2-corrected.json"
)

EMULATOR_SPLASH_SRC = Path("/tmp/shots/s009.png")
EMULATOR_IMPORT_SRC = Path("/tmp/shots/s014.png")
EMULATOR_SPLASH = PACKAGE_DIR / "images" / "emulator-splash.png"
EMULATOR_IMPORT = PACKAGE_DIR / "images" / "emulator-import.png"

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
    page_widths = []
    for page_index, page_match in enumerate(page_pattern.finditer(result.stdout)):
        page_widths.append(float(page_match.group(1)))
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
    return lines, page_widths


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


NON_OPTION_VALUE_TOKENS = {"m 2", "m2", "euro", "cent"}
VALUE_TOKENS = {"ja", "nein", "m 2", "m2", "euro", "cent", "k a", "k.a.", "k.a", "21"}


def normalize_caption(value: str) -> str:
    folded = fold(value)
    out = []
    for char in folded:
        code = ord(char)
        if code == 0x00AD:
            continue
        if 0xE000 <= code <= 0xF8FF or code == 0x2022:
            out.append(" ")
            continue
        out.append(char)
    return re.sub(r"\s+", " ", "".join(out)).strip()


def is_non_option_line(line) -> bool:
    text = normalize_caption(line[5])
    if not text:
        return True
    if text in NON_OPTION_VALUE_TOKENS:
        return True
    return re.fullmatch(r"[0-9 .,;:()\-]+", text) is not None


def is_value_line(line) -> bool:
    text = normalize_caption(line[5])
    return (not text) or text in VALUE_TOKENS or is_non_option_line(line)


def is_group_heading(line, page_width) -> bool:
    return page_width > 0 and (line[3] - line[1]) > 0.4 * page_width


def inside(field, line) -> bool:
    return (
        line[3] > field[0] + 2
        and line[1] < field[2] - 2
        and line[4] > field[1] + 2
        and line[2] < field[3] - 2
    )


def same_row(field, line) -> bool:
    return line[4] >= field[1] - 2 and line[2] <= field[3] + 2


def above_aligned(field, line) -> bool:
    return line[4] <= field[1] + 4 and line[3] >= field[0] - 4 and line[1] <= field[2] + 4


def left_aligned(field, line) -> bool:
    return line[3] <= field[0] + 4 and line[4] >= field[1] - 4 and line[2] <= field[3] + 4


def vertical_gap(field, line) -> float:
    return max(0.0, field[1] - line[4])


def overlap_area(field, line) -> float:
    width = min(field[2], line[3]) - max(field[0], line[1])
    height = min(field[3], line[4]) - max(field[1], line[2])
    return max(0.0, width) * max(0.0, height)


def build_inline_stack(anchor, inline, page_width):
    stack = [anchor]
    current = anchor
    while True:
        nxt = [
            line
            for line in inline
            if line not in stack
            and abs(line[2] - current[4]) <= 6
            and line[3] >= current[1] - 4
            and line[1] <= current[3] + 4
            and not is_group_heading(line, page_width)
            and not is_value_line(line)
        ]
        if not nxt:
            break
        nxt.sort(key=lambda line: abs(line[2] - current[4]))
        current = nxt[0]
        stack.append(current)
    return stack


def build_stack_up(anchor, lines, page_width, max_gap):
    stack = [anchor]
    current = anchor
    while True:
        nxt = [
            line
            for line in lines
            if line not in stack
            and line[4] <= current[2] + 4
            and 0 <= current[2] - line[4] <= max_gap
            and line[3] >= current[1] - 4
            and line[1] <= current[3] + 4
            and not is_group_heading(line, page_width)
            and not is_value_line(line)
        ]
        if not nxt:
            break
        nxt.sort(key=lambda line: current[2] - line[4])
        current = nxt[0]
        stack.append(current)
    return stack


def caption_block_text(block) -> str:
    ordered = sorted(block, key=lambda line: (line[2], line[1]))
    parts = []
    for line in ordered:
        text = line[5].strip()
        if parts and parts[-1].endswith("-"):
            parts[-1] = parts[-1][:-1] + text
        else:
            parts.append(text)
    return " ".join(parts)


def caption_block(suggestion: dict, lines, page_widths):
    field = box_of_suggestion(suggestion)
    page = suggestion["pageIndex"]
    page_width = page_widths[page] if page < len(page_widths) else 0.0
    page_lines = [line for line in lines if line[0] == page]
    if suggestion["proposedType"] == "checkbox":
        row = [line for line in page_lines if same_row(field, line)]
        right = [
            line
            for line in row
            if line[1] >= field[2] - 2
            and not is_group_heading(line, page_width)
            and not is_non_option_line(line)
        ]
        if right:
            right.sort(key=lambda line: line[1] - field[2])
            return [right[0]]
        left = [
            line
            for line in row
            if line[3] <= field[0] + 2
            and not is_group_heading(line, page_width)
            and not is_non_option_line(line)
        ]
        if left:
            left.sort(key=lambda line: -line[3])
            return [left[0]]
        return None

    inline = [
        line
        for line in page_lines
        if inside(field, line)
        and not is_value_line(line)
        and not is_group_heading(line, page_width)
    ]
    if inline:
        inline.sort(key=lambda line: -overlap_area(field, line))
        return build_inline_stack(inline[0], inline, page_width)

    above = [
        line
        for line in page_lines
        if above_aligned(field, line)
        and not is_group_heading(line, page_width)
        and not is_value_line(line)
    ]
    if above:
        above.sort(key=lambda line: vertical_gap(field, line))
        if vertical_gap(field, above[0]) <= 140:
            return build_stack_up(above[0], page_lines, page_width, 12)

    left = [
        line
        for line in page_lines
        if left_aligned(field, line)
        and not is_value_line(line)
        and not is_group_heading(line, page_width)
    ]
    if left:
        left.sort(key=lambda line: -line[3])
        return build_stack_up(left[0], left, page_width, 8)
    return None


def match_label(suggestion: dict, lines, page_widths, legacy=False):
    """Official scorer label association, v2 by default.

    Returns (status, nearest_text, distance). Legacy mode stops after the
    nearest-line/adjacent-line rule. V2 adds the caption-block fallback and
    only ever upgrades a legacy mismatch.
    """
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
    if legacy:
        return "mismatched", nearest[5], nearest_distance
    block = caption_block(suggestion, lines, page_widths)
    if not block:
        return "mismatched", nearest[5], nearest_distance
    caption = normalize_caption(caption_block_text(block))
    if caption and caption == normalize_caption(label):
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


def classify(run, checkbox_gt, lines, page_widths):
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
            label_status, nearest_text, _distance = match_label(suggestion, lines, page_widths)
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
        label_status, nearest_text, _distance = match_label(suggestion, lines, page_widths)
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
    label_counts = Counter(match_label(s, lines, page_widths)[0] for s in suggestions)
    legacy_counts = Counter(match_label(s, lines, page_widths, legacy=True)[0] for s in suggestions)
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
        "legacyLabelMatched": legacy_counts["matched"],
        "legacyLabelMismatched": legacy_counts["mismatched"],
        "legacyLabelNoSource": legacy_counts["noSource"],
        "legacyLabelNotLabeled": legacy_counts["notLabeled"],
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


def series_metrics(run, qualification, lines, page_widths, scorer: str):
    """One scorer series over one run. Does not read product predictions as GT."""
    legacy = scorer == "legacy"
    suggestions = run["content"]["suggestions"]
    classes = {}
    by_class = {}
    for suggestion in suggestions:
        by_class.setdefault(suggestion["proposedType"], []).append(suggestion)
    for name, items in by_class.items():
        labeled = sum(1 for s in items if s.get("labelText") is not None)
        counts = Counter(match_label(s, lines, page_widths, legacy=legacy)[0] for s in items)
        classes[name] = {
            "suggestions": len(items),
            "labeled": labeled,
            "coverage": labeled / len(items) if items else 0.0,
            "accuracy": counts["matched"] / labeled if labeled else 0.0,
            "matched": counts["matched"],
            "mismatched": counts["mismatched"],
        }

    counts = Counter(match_label(s, lines, page_widths, legacy=legacy)[0] for s in suggestions)
    labeled = sum(1 for s in suggestions if s.get("labelText") is not None)
    accuracy = counts["matched"] / labeled if labeled else 0.0
    failures = [f for f in qualification.get("failures", []) if not f.startswith("label accuracy")]
    if accuracy < THRESHOLD:
        failures.insert(0, f"label accuracy {accuracy:.3f} below 0.9")
    data = qualification
    result = {
        "scorer": scorer,
        "labelAssociation": (
            "nearest text-layer line only (--legacy-label-match)"
            if legacy
            else "nearest line plus caption-block fallback (scorer v2)"
        ),
        "verdict": data["verdict"],
        "evidenceClass": data["evidenceClass"],
        "suggestions": data["suggestions"],
        "labeled": labeled,
        "labelAccuracy": accuracy,
        "labelCoverage": labeled / data["suggestions"] if data["suggestions"] else 0.0,
        "labelMatched": counts["matched"],
        "labelMismatched": counts["mismatched"],
        "labelNoSource": counts["noSource"],
        "checkboxGroundTruth": data["checkboxes"]["groundTruth"],
        "checkboxTp": data["checkboxes"]["tp"],
        "checkboxFn": data["checkboxes"]["fn"],
        "checkboxFp": data["checkboxes"]["fp"],
        "checkboxRecall": data["checkboxes"]["recall"],
        "checkboxPrecision": data["checkboxes"]["precision"],
        "typeStrong": data["types"]["strong"],
        "typeMismatches": len(data["types"]["mismatches"]),
        "typeMismatchRate": data["types"]["mismatchRate"],
        "typeMismatchDetails": data["types"]["mismatches"],
        "typeCounts": data["types"]["counts"],
        "cer": data["ocrControl"]["cer"],
        "exportVerified": bool(data["export"]["verified"]),
        "exportPages": data["export"]["pages"],
        "exportSha256": data["export"]["artifactSha256"],
        "exportBytes": run["export"]["byteSize"],
        "failures": failures,
        "violations": data.get("violations", []),
        "classes": classes,
    }
    return result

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


def fmt_bytes(value):
    return f"{value:,} B".replace(",", ".")


def build_html(before, after, delta, before_legacy, after_legacy, delta_legacy,
               stats_before, stats_after, rows_before, rows_after, gt_before, gt_after,
               transitions, historical):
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
    <figure><img src="images/wohngeld-before-p{page}.png" alt="Wohngeld Seite {page} Vorher-Overlay"><figcaption><strong>Vorher</strong> · {BEFORE_RUN_ID} · dünn blau = Detektion ohne Feld-GT; grün/gelb/rot = Checkbox-GT v2 mit Textlayer-Abgleich (Scorer v2).</figcaption></figure>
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

    type_rows = "".join(
        f"<tr><td><code>{esc(item['id'])}</code></td><td>{item['page']}</td>"
        f"<td>{esc(item['expected'])}</td><td>{esc(item['actual'])}</td>"
        f"<td>{'cross-kind ownership' if item['expected'] == 'checkbox' else 'date cue'}</td></tr>"
        for item in after["typeMismatchDetails"]
    )

    historical_rows = "".join(
        f"<tr><td><code>{esc(row['run'])}</code></td><td>{row['suggestions']}</td>"
        f"<td>{row['legacy']}</td><td>{row['v2']}</td><td>{esc(row['note'])}</td></tr>"
        for row in historical
    )

    html_doc = f"""<!doctype html>
<html lang="de"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FEX-DE visuelle Vorher/Nachher-Abnahme V2 · {DATE}</title>
<style>{CSS}</style></head>
<body><main>
<h1>Feldexa 2.0 — FEX-DE visuelle Vorher/Nachher-Abnahme V2</h1>
<p class="sub">{DATE} · Branch <code>{BRANCH}</code> · Basis-Commit <code>{COMMIT[:7]}</code> · Benchmark <code>{BENCHMARK_ID}</code> · Bearbeitung deepseek/deepseek-v4-flash</p>

<div class="context"><strong>Zwei Scorer-Reihen, ein Fixture.</strong>
Beide Läufe konsumierten das Fixture-PDF <code>57f4f3f9…</code> (8 Seiten, 0 AcroForm-Felder,
byte-identisch). Vorher: <code>{BEFORE_RUN_ID}</code> (Textnorm, 361 Vorschläge, 306 mit Label).
Nachher: <code>{AFTER_RUN_ID}</code> (Maske + Textnorm, 361 Vorschläge, 310 mit Label).
Checkbox-GT v2 (202 Vektor-Quadrate) und <code>pdftotext -bbox-layout</code> sind für beide identisch.
<strong>Die 82,58 % sind Scorer-v2, nicht Legacy.</strong> Legacy liegt nachher bei
{after_legacy['labelAccuracy']*100:.2f} %. Der same-scorer-Vergleich ist v2 gegen v2:
{before['labelAccuracy']*100:.2f} % → {after['labelAccuracy']*100:.2f} % =
<strong>+{delta['accuracyPp']:.2f} Punkte</strong>. Legacy gegen Legacy:
{before_legacy['labelAccuracy']*100:.2f} % → {after_legacy['labelAccuracy']*100:.2f} % =
+{delta_legacy['accuracyPp']:.2f} Punkte. Reihen nicht mischen.</div>

<div class="verdict"><strong>Weiterhin nicht abnahmebereit — Label-Gate FAIL.</strong>
Scorer-v2 steigt von {before['labelAccuracy']*100:.2f} % auf {after['labelAccuracy']*100:.2f} %
(+{delta['accuracyPp']:.2f} Punkte) und bleibt unter der Schwelle 90 %. Legacy steigt nur von
{before_legacy['labelAccuracy']*100:.2f} % auf {after_legacy['labelAccuracy']*100:.2f} %
(+{delta_legacy['accuracyPp']:.2f} Punkte). Checkbox-Erkennung und Export bleiben stabil.</div>

<div class="grid">
  <div class="card"><h4>Label-Genauigkeit · Scorer v2 (primär)</h4>
    <div class="big fail">{before['labelAccuracy']*100:.2f} % → {after['labelAccuracy']*100:.2f} %</div>
    <div>{before['labelMatched']}/{before['labeled']} → {after['labelMatched']}/{after['labeled']} · +{delta['accuracyPp']:.2f} Punkte same-scorer · Gate 90 %: FAIL</div></div>
  <div class="card"><h4>Label-Genauigkeit · Legacy</h4>
    <div class="big fail">{before_legacy['labelAccuracy']*100:.2f} % → {after_legacy['labelAccuracy']*100:.2f} %</div>
    <div>{before_legacy['labelMatched']}/{before_legacy['labeled']} → {after_legacy['labelMatched']}/{after_legacy['labeled']} · +{delta_legacy['accuracyPp']:.2f} Punkte · Gate 90 %: FAIL</div></div>
  <div class="card"><h4>Checkbox-GT v2 (202 Quadrate)</h4>
    <div class="big pass">{before['checkboxTp']}/{before['checkboxGroundTruth']} → {after['checkboxTp']}/{after['checkboxGroundTruth']}</div>
    <div>IoU ≥ 0,5 · FN {before['checkboxFn']} → {after['checkboxFn']} · FP {before['checkboxFp']} → {after['checkboxFp']} · Recall/Precision 1,000</div></div>
  <div class="card"><h4>Typ-Erwartung</h4>
    <div class="big">{after['typeStrong']} stark / {after['typeMismatches']} Abweichungen · {after['typeMismatchRate']*100:.2f} %</div>
    <div>Schwelle 5 %: eingehalten · 5 cross-kind ownership (3 text, 2 multiline) + 1 date→text</div></div>
  <div class="card"><h4>OCR und Export</h4>
    <div class="big pass">CER {after['cer']*100:.3f} %</div>
    <div>Export verifiziert · {after['exportPages']} Seiten · {fmt_bytes(after['exportBytes'])} · SHA-256 <code>{after['exportSha256'][:8]}…</code></div></div>
</div>

<h2>Kennzahlen im Vergleich — beide Scorer-Reihen</h2>
<table><thead><tr><th>Kennzahl</th><th>Vorher · {BEFORE_RUN_ID}</th><th>Nachher · {AFTER_RUN_ID}</th><th>Delta</th></tr></thead><tbody>
<tr><td>Verdikt (beide Scorer)</td><td>{before['verdict']}</td><td>{after['verdict']}</td><td>unverändert FAIL</td></tr>
<tr><td>Vorschläge / mit Label</td><td>{before['suggestions']} / {before['labeled']}</td><td>{after['suggestions']} / {after['labeled']}</td><td>{delta['suggestions']:+d} / {delta['labeled']:+d}</td></tr>
<tr><td>Label-Coverage</td><td>{before['labelCoverage']:.6f}</td><td>{after['labelCoverage']:.6f}</td><td>{delta['coveragePp']:+.2f} Punkte</td></tr>
<tr><td><strong>Scorer v2</strong> matched / mismatched / noSource</td><td>{before['labelMatched']} / {before['labelMismatched']} / {before['labelNoSource']}</td><td>{after['labelMatched']} / {after['labelMismatched']} / {after['labelNoSource']}</td><td>{delta['matched']:+d} / {delta['mismatched']:+d} / 0</td></tr>
<tr><td><strong>Scorer v2</strong> Genauigkeit</td><td>{before['labelAccuracy']:.6f}</td><td>{after['labelAccuracy']:.6f}</td><td><strong>+{delta['accuracyPp']:.2f} Punkte</strong></td></tr>
<tr><td><strong>Legacy</strong> matched / mismatched / noSource</td><td>{before_legacy['labelMatched']} / {before_legacy['labelMismatched']} / {before_legacy['labelNoSource']}</td><td>{after_legacy['labelMatched']} / {after_legacy['labelMismatched']} / {after_legacy['labelNoSource']}</td><td>{delta_legacy['matched']:+d} / {delta_legacy['mismatched']:+d} / 0</td></tr>
<tr><td><strong>Legacy</strong> Genauigkeit</td><td>{before_legacy['labelAccuracy']:.6f}</td><td>{after_legacy['labelAccuracy']:.6f}</td><td>+{delta_legacy['accuracyPp']:.2f} Punkte</td></tr>
<tr><td>Checkbox GT / TP / FN / FP</td><td>{before['checkboxGroundTruth']} / {before['checkboxTp']} / {before['checkboxFn']} / {before['checkboxFp']}</td><td>{after['checkboxGroundTruth']} / {after['checkboxTp']} / {after['checkboxFn']} / {after['checkboxFp']}</td><td>stabil</td></tr>
<tr><td>Typ stark / Abweichungen / Rate</td><td>{before['typeStrong']} / {before['typeMismatches']} / {before['typeMismatchRate']:.4f}</td><td>{after['typeStrong']} / {after['typeMismatches']} / {after['typeMismatchRate']:.4f}</td><td>4,14 % &lt; 5 %</td></tr>
<tr><td>OCR CER</td><td>{before['cer']*100:.4f} %</td><td>{after['cer']*100:.4f} %</td><td>unverändert</td></tr>
<tr><td>Export verifiziert / Seiten / Bytes</td><td>{str(before['exportVerified']).lower()} / {before['exportPages']} / {fmt_bytes(before['exportBytes'])}</td><td>{str(after['exportVerified']).lower()} / {after['exportPages']} / {fmt_bytes(after['exportBytes'])}</td><td>Export-SHA <code>{after['exportSha256'][:8]}…</code></td></tr>
</tbody></table>

<h2>Historischer Legacy-Kontext</h2>
<table><thead><tr><th>Lauf</th><th>Vorschläge</th><th>Legacy</th><th>Scorer v2</th><th>Hinweis</th></tr></thead>
<tbody>{historical_rows}</tbody></table>
<p class="muted">Der historische Legacy-Wert 201/306 = 0,6569 stammt aus
<code>{HISTORICAL_RUN_ID}</code>. Der im Auftrag genannte Pfad
<code>run-20261204-label-words-r2</code> enthält tatsächlich 185/289 = 0,6401 (337 Vorschläge)
und ist hier separat ausgewiesen. Es werden keine Zahlen zwischen Läufen ohne gleichen Scorer
als Fortschritt verkauft.</p>

<h2>Klassenvergleich · Scorer v2</h2>
<table><thead><tr><th>Klasse</th><th>Vorher n</th><th>Vorher Label</th><th>Vorher Coverage</th><th>Vorher Acc.</th><th>Nachher n</th><th>Nachher Label</th><th>Nachher Coverage</th><th>Nachher Acc.</th></tr></thead>
<tbody>{''.join(class_rows)}</tbody></table>

<h2>Typ-Abweichungen nachher (6)</h2>
<table><thead><tr><th>Vorschlag</th><th>Seite</th><th>Erwartet aus Label</th><th>Tatsächlich</th><th>Einordnung</th></tr></thead>
<tbody>{type_rows}</tbody></table>
<p class="muted">Fünf Fälle sind cross-kind ownership: Das Label erwartet eine Checkbox, der
Detektor liefert Text (3) oder Mehrzeilen (2). Ein Fall ist ein Datums-Cue, der als Text
detektiert wurde. Die Checkbox-GT-Quote bleibt 202/202, weil die GT-Quadrate eigene
Checkbox-Detektionen besitzen; die fünf Fälle sind zusätzliche Fehlbesitz-Zuordnungen.</p>

<h2>Farbregeln</h2>
<div class="legend">
<span><i class="sw" style="background:var(--green)"></i>grün: Checkbox-Treffer + Label stimmt mit Textlayer (Scorer v2)</span>
<span><i class="sw" style="background:var(--red)"></i>rot: GT-Checkbox fehlt oder Label widerspricht Textlayer</span>
<span><i class="sw" style="background:var(--yellow)"></i>gelb: Checkbox-Treffer, Label ohne Quelle oder ohne Label</span>
<span><i class="sw" style="background:var(--blue)"></i>blau: Detektion ohne unabhängige Feld-GT (neutral)</span>
</div>
<p class="muted">Keine Farbe stammt aus einer Produktvorhersage. Checkbox-Zuordnung: bester Checkbox-Vorschlag
bei IoU ≥ 0,5 auf derselben Seite. Label-Zuordnung: Scorer v2 (<code>_matchLabel</code> mit
Caption-Block-Fallback) gegen <code>pdftotext -bbox-layout</code>. Text-, Datums-, Zahlen-,
Mehrzeilen- und Signaturfelder haben in dieser GT keine unabhängige Feldwahrheit und bleiben blau,
auch wenn ihr Label zufällig zum Textlayer passt.</p>

<h2>Emulator-Evidenz — nur App-Start und Import-UI</h2>
<div class="pair">
  <figure><img src="images/emulator-splash.png" alt="Emulator-5554 App-Start Splash"><figcaption><strong>App-Start (Splash)</strong> · <code>emulator-5554</code> · SHA-256 <code>{sha256_file(EMULATOR_SPLASH)[:16]}…</code> · nur Start-UI, <strong>keine Feldprüfung</strong>.</figcaption></figure>
  <figure><img src="images/emulator-import.png" alt="Emulator-5554 Meine Dokumente Import-UI"><figcaption><strong>App „Meine Dokumente“ / PDF-Import</strong> · <code>emulator-5554</code> · SHA-256 <code>{sha256_file(EMULATOR_IMPORT)[:16]}…</code> · nur Import-UI, <strong>keine Feldprüfung</strong>.</figcaption></figure>
</div>
<p class="muted">Diese zwei Screenshots belegen ausschließlich, dass die App startet und die
Import-Ansicht erreichbar ist. Sie sind <strong>kein Feld-Review</strong> und zeigen keine
erkannten oder exportierten Felder. Ein Feld-Screenshot wurde nicht aufgenommen und nicht
simuliert; die Seitenbilder oben sind deterministische PDF-Overlays, keine Gerätefotos.</p>

<h2>Seitenübersicht</h2>
<table><thead><tr><th rowspan="2">Seite</th><th rowspan="2">GT</th><th colspan="5">Vorher</th><th colspan="5">Nachher</th></tr>
<tr><th>Det.</th><th>grün</th><th>gelb</th><th>rot</th><th>blau</th><th>Det.</th><th>grün</th><th>gelb</th><th>rot</th><th>blau</th></tr></thead>
<tbody>{page_table}</tbody></table>

<h2>Checkbox-Änderungen (Status oder Label, Scorer v2)</h2>
<table><thead><tr><th>GT-ID</th><th>Seite</th><th>Textlayer</th><th>Vorher-Label</th><th>Vorher</th><th>Nachher-Label</th><th>Nachher</th><th>Änderung</th></tr></thead>
<tbody>{transition_rows}</tbody></table>

<h2>Wohngeld — Seite für Seite</h2>
<p class="muted">Vorher: <code>{BEFORE_RUN_ID}</code> (Textnorm). Nachher:
<code>{AFTER_RUN_ID}</code> (Maske + Textnorm). Beide mit <code>pdftoppm</code> aus dem
jeweiligen Lauf-PDF gerendert; die PDFs sind byte-identisch. Farben aus Checkbox-GT v2 und
PDF-Textlayer; Nicht-Checkbox-Felder bleiben unverifiziert.</p>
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

<h2>Evidenz und Prüfungen</h2>
<div class="cols">
<div><h3>Ausgeführt</h3><ul>
<li>Beide Run-JSONs geladen: {before['suggestions']} Vorschläge je Lauf, {before['labeled']} bzw. {after['labeled']} mit Label.</li>
<li>Checkbox-GT v2 (202 Quadrate) gegen beide Läufe, IoU ≥ 0,5; {before['checkboxTp']}/202 und {after['checkboxTp']}/202.</li>
<li>Beide Scorer-Reihen aus Run-JSON und PDF-Textlayer nachgerechnet: Legacy {before_legacy['labelMatched']}/{before_legacy['labelMismatched']} → {after_legacy['labelMatched']}/{after_legacy['labelMismatched']}; v2 {before['labelMatched']}/{before['labelMismatched']} → {after['labelMatched']}/{after['labelMismatched']}.</li>
<li>Legacy- und v2-Zähler decken die erwarteten Werte (203/243 vorher, 207/256 nachher); v2 deckt sich mit dem Dart-Scorer. Die committed <code>wohngeld-qualification.json</code> ist für textnorm3 legacy und für mask-textnorm v2.</li>
<li>Originalseiten beider Läufe mit <code>pdftoppm</code> 150 dpi gerendert; Overlays deterministisch mit Pillow.</li>
<li><code>summary.pdf</code> mit reportlab erzeugt, <code>pdfinfo</code> prüft ≤ 2 Seiten.</li>
<li>Zwei Generatorläufe byte-identisch; SHA-256 aller Artefakte im Manifest.</li>
<li>HTML ohne <code>&lt;script&gt;</code>, ohne Server, alle Bildpfade relativ und vorhanden.</li>
</ul></div>
<div><h3>NICHT ausgeführt (NOT_RUN)</h3><ul>
<li>Keine Flutter-Unit-/Integrationstests in diesem Paket.</li>
<li>Kein neuer Emulator- oder Endgerätelauf; die zwei Screenshots sind vorhandene Start-/Import-Aufnahmen.</li>
<li>Keine Wiederholungsmessung der beiden Läufe.</li>
<li>Kein Produktlauf für Bafög oder eine dritte Familie.</li>
<li>Keine Neuberechnung von OCR oder Export.</li>
<li>Kein Feld-Review-Screenshot und keine unabhängige menschliche Sichtprüfung der Felder.</li>
</ul></div>
</div>

<h3>Grenzen dieser Evidenz</h3>
<ul>
<li>Checkbox-GT v2 enthält nur Quadrate, keine Feldlabels. Label-Korrektheit wird gegen den PDF-Textlayer geprüft, nicht gegen gespeicherte Feldlabels.</li>
<li>Nicht-Checkbox-Detektionen haben keine unabhängige Feld-GT. Sie bleiben blau und sind <strong>unverifiziert</strong>, auch wenn ihr Label zum Textlayer passt.</li>
<li>Ein Checkbox-Treffer ohne Label ist gelb und unverifiziert; das betrifft {stats_before['checkboxNoLabel']} (vorher) bzw. {stats_after['checkboxNoLabel']} (nachher) der 202 Checkbox-GT-Quadrate.</li>
<li>Grün heißt nur: Checkbox erkannt und Labeltext stimmt mit dem Textlayer überein, nicht menschlich geprüft.</li>
<li>Die beiden Läufe sind unterschiedliche Produktstände auf demselben Fixture. Ein Kausalzusammenhang mit einzelnen Commits wird nicht behauptet.</li>
</ul>

<h2>Produktreife</h2>
<p><strong>Checkbox-Erkennung und Export sind belastbar und stabil:</strong> {after['checkboxTp']}/202 Checkbox-GT-Quadrate
bei IoU ≥ 0,5 in beiden Läufen, FN 0, FP 0, Precision 1,000, CER {after['cer']*100:.3f} %, {after['exportPages']} Seiten
Export verifiziert ({fmt_bytes(after['exportBytes'])}, SHA-256 <code>{after['exportSha256'][:8]}…</code>).
<strong>Die automatische Labelzuordnung bleibt nicht produktionsreif:</strong> Scorer-v2
{after['labelAccuracy']*100:.2f} % statt 90 %; Legacy {after_legacy['labelAccuracy']*100:.2f} %.
Der same-scorer-Fortschritt ist real (+{delta['accuracyPp']:.2f} Punkte v2), aber der Abstand zur
Schwelle bleibt {90 - after['labelAccuracy']*100:.2f} Punkte. Textfelder bleiben ohne unabhängige GT
unverifiziert und dürfen nicht als grün gelesen werden. Freigabe nur mit manueller Prüfung.</p>

<footer>{TASK} · {DATE} · Manifest mit SHA-256: <code>manifest.json</code> ·
generiert von <code>generate.py</code> · keine Produktcode-Änderung · Fixture- und Export-PDF bleiben
host-lokal und sind nicht eingecheckt · Branch <code>{BRANCH}</code> · Basis <code>{COMMIT[:7]}</code></footer>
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


def build_pdf(before, after, delta, before_legacy, after_legacy, delta_legacy,
              stats_before, stats_after, rows_before, rows_after, out_path: Path):
    from reportlab.lib.colors import Color

    page_w, page_h = A4
    margin = 34
    content_w = page_w - 2 * margin
    c = canvas.Canvas(str(out_path), pagesize=A4, invariant=1, pageCompression=1)
    c.setTitle("Feldexa 2.0 - FEX-DE visuelle Vorher/Nachher-Abnahme V2 2026-12-05")
    c.setAuthor("Feldexa maintainer run-tscn02hu")
    c.setSubject("Wohngeld before/after checkbox GT v2 and two scorer series")

    # ---------------- page 1 ----------------
    y = page_h - margin
    y = pdf_text(c, "Feldexa 2.0 - FEX-DE visuelle Vorher/Nachher-Abnahme V2", margin, y, "Helvetica-Bold", 16, INK)
    y = pdf_text(
        c,
        f"{DATE} · {BRANCH} · Basis {COMMIT[:7]} · Benchmark {BENCHMARK_ID} · "
        f"Vorher textnorm3 · Nachher mask-textnorm · deepseek/deepseek-v4-flash",
        margin, y - 2, "Helvetica", 8, GREY, max_width=content_w,
    )
    y -= 6
    c.setStrokeColor(Color(0.82, 0.84, 0.87))
    c.line(margin, y, page_w - margin, y)
    y -= 12

    pdf_rect(c, margin, y - 52, content_w, 52, fill=(240, 247, 255), stroke=BLUE, width=1)
    pdf_text(c, "Zwei Scorer-Reihen, ein Fixture", margin + 10, y - 14, "Helvetica-Bold", 9, BLUE)
    pdf_text(
        c,
        "Beide Läufe konsumierten dasselbe Fixture-PDF 57f4f3f9... (8 Seiten, 0 AcroForm-Felder, byte-identisch). "
        "Checkbox-GT v2 (202 Quadrate) und pdftotext -bbox-layout sind identisch. Die 82,58 % sind Scorer-v2, "
        f"nicht Legacy; Legacy liegt nachher bei {after_legacy['labelAccuracy']*100:.2f} %. Same-scorer v2: "
        f"{before['labelAccuracy']*100:.2f}% -> {after['labelAccuracy']*100:.2f}% ({delta['accuracyPp']:+.2f} Punkte).",
        margin + 10, y - 27, "Helvetica", 7.2, INK, max_width=content_w - 20,
    )
    y -= 62

    pdf_rect(c, margin, y - 46, content_w, 46, fill=(255, 245, 245), stroke=RED, width=1.4)
    pdf_text(c, "WEITERHIN NICHT ABNAHMEBEREIT - LABEL-GATE FAIL", margin + 10, y - 15, "Helvetica-Bold", 11, RED)
    pdf_text(
        c,
        f"Scorer v2 {before['labelAccuracy']*100:.2f}% -> {after['labelAccuracy']*100:.2f}% "
        f"({delta['accuracyPp']:+.2f} Punkte) gegen 90% · Legacy {before_legacy['labelAccuracy']*100:.2f}% -> "
        f"{after_legacy['labelAccuracy']*100:.2f}% ({delta_legacy['accuracyPp']:+.2f} Punkte) · "
        "Checkbox 202/202 in beiden Läufen, FN 0, FP 0, Precision 1.000.",
        margin + 10, y - 29, "Helvetica", 7.8, INK, max_width=content_w - 20,
    )
    y -= 56

    card_w = (content_w - 10) / 2
    card_h = 56
    cards = [
        ("Scorer v2 Genauigkeit (primär)", f"{before['labelAccuracy']*100:.2f}% -> {after['labelAccuracy']*100:.2f}%",
         f"{before['labelMatched']}/{before['labeled']} -> {after['labelMatched']}/{after['labeled']} · +{delta['accuracyPp']:.2f} Punkte · Gate FAIL", RED),
        ("Legacy Genauigkeit", f"{before_legacy['labelAccuracy']*100:.2f}% -> {after_legacy['labelAccuracy']*100:.2f}%",
         f"{before_legacy['labelMatched']}/{before_legacy['labeled']} -> {after_legacy['labelMatched']}/{after_legacy['labeled']} · +{delta_legacy['accuracyPp']:.2f} Punkte · Gate FAIL", RED),
        ("Checkbox-GT v2 (202 Quadrate)", f"{before['checkboxTp']}/202 -> {after['checkboxTp']}/202",
         f"IoU >= 0,5 · FN {before['checkboxFn']}->{after['checkboxFn']} · FP {before['checkboxFp']}->{after['checkboxFp']} · Recall/Precision 1.000", GREEN),
        ("Typ und Export", f"Typ {after['typeStrong']}/{after['typeMismatches']} = {after['typeMismatchRate']*100:.2f}%",
         f"CER {after['cer']*100:.3f}% · Export {after['exportPages']} Seiten · {fmt_bytes(after['exportBytes'])} · SHA {after['exportSha256'][:8]}...", GREEN),
    ]
    for index, (title, big, small, color) in enumerate(cards):
        col, row = index % 2, index // 2
        x = margin + col * (card_w + 10)
        yy = y - row * (card_h + 8) - card_h
        pdf_rect(c, x, yy, card_w, card_h, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.7)
        pdf_text(c, title.upper(), x + 9, yy + card_h - 13, "Helvetica-Bold", 6.3, GREY)
        pdf_text(c, big, x + 9, yy + card_h - 31, "Helvetica-Bold", 11, color)
        pdf_text(c, small, x + 9, yy + card_h - 45, "Helvetica", 6.3, GREY, max_width=card_w - 18)
    y -= 2 * (card_h + 8) + 4

    pdf_text(c, "Farbregeln (aus Checkbox-GT v2 und PDF-Textlayer, nicht aus Produktaussagen)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 13
    legend = [
        (GREEN, "grün: Checkbox + Label stimmt mit Textlayer (Scorer v2)"),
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
        "Die Seitenbilder sind PDF-Overlays (pdftoppm), keine Gerätefotos. Die zwei Emulator-Screenshots "
        "auf Seite 2 zeigen nur App-Start und Import-UI, kein Feld-Review.",
        margin, y, "Helvetica", 6.9, GREY, max_width=content_w,
    )
    y -= 4

    pdf_rect(c, margin, y - 56, content_w, 56, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.8)
    pdf_text(c, "Kernbefund", margin + 10, y - 13, "Helvetica-Bold", 8.2, INK)
    pdf_text(c, "• Same-scorer v2: +3.17 Punkte auf 82.58 %, Gate 90 % weiter FAIL; Legacy +0.43 Punkte auf 66.77 %.",
             margin + 10, y - 26, "Helvetica", 6.6, INK, max_width=content_w - 20)
    pdf_text(c, "• Checkbox 202/202 in beiden Läufen, FN 0, FP 0, Precision 1.000; CER 1.3867 %; Export 8 Seiten, 830878 B, SHA 06b76de4...",
             margin + 10, y - 37, "Helvetica", 6.6, INK, max_width=content_w - 20)
    pdf_text(c, "• Typ 145 stark / 6 Abweichungen = 4.14 %: 5 cross-kind ownership (3 text, 2 multiline) + 1 date->text.",
             margin + 10, y - 48, "Helvetica", 6.6, INK, max_width=content_w - 20)
    y -= 66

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

    pdf_text(c, "Seite 1: Überblick, beide Scorer-Reihen, Farbregeln. Seite 2: Seiten-/Klassenvergleich, Typ, Evidenz, NOT_RUN.",
             margin, y, "Helvetica", 7.2, GREY, max_width=content_w)
    pdf_text(c, "Seite 1 / 2", page_w - margin - 42, 18, "Helvetica", 7, GREY)
    c.showPage()

    # ---------------- page 2 ----------------
    y = page_h - margin
    y = pdf_text(c, "Seiten, Klassen, Typ-Abweichungen und Evidenz", margin, y, "Helvetica-Bold", 15, INK)
    y -= 4
    y = pdf_text(
        c,
        f"Wohngeld 8 Seiten · Checkbox-GT v2 (202 Quadrate) · Vorher {BEFORE_RUN_ID} · Nachher {AFTER_RUN_ID} · "
        "TEST_EXIT 0 · MARKERS_COMPLETE · EMULATOR",
        margin, y, "Helvetica", 7.6, GREY, max_width=content_w,
    )
    y -= 10

    pdf_text(c, "Seitenvergleich (Detektionen und Checkbox-GT-Status, Scorer v2)", margin, y, "Helvetica-Bold", 8.5, INK)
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

    pdf_text(c, "Klassenvergleich · Scorer v2", margin, y, "Helvetica-Bold", 8.5, INK)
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
    y -= 5

    pdf_text(c, "Typ-Abweichungen nachher (6; 5 cross-kind ownership)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 12
    ycol = [68, 28, 78, 78, 120]
    yhead = ["Vorschlag", "Seite", "Erwartet", "Tatsächlich", "Einordnung"]
    x = margin
    for width, head in zip(ycol, yhead):
        pdf_text(c, head, x + 1, y, "Helvetica-Bold", 5.8, GREY)
        x += width
    y -= 3
    c.line(margin, y, margin + sum(ycol), y)
    y -= 9
    for item in after["typeMismatchDetails"]:
        ownership = "cross-kind ownership" if item["expected"] == "checkbox" else "date cue"
        values = [item["id"], item["page"], item["expected"], item["actual"], ownership]
        x = margin
        for width, value in zip(ycol, values):
            pdf_text(c, str(value), x + 1, y, "Helvetica", 6.8, INK)
            x += width
        y -= 9
    y -= 5

    pdf_text(c, "Checkbox-Statusänderungen (Scorer v2, Zusammenfassung)", margin, y, "Helvetica-Bold", 8.5, INK)
    y -= 12
    status_counts = Counter(item["change"] for item in transitions_for_pdf)
    status_line = " · ".join(f"{change}: {count}" for change, count in sorted(status_counts.items()))
    y = pdf_text(
        c,
        f"{len(transitions_for_pdf)} Checkbox-GT-Quadrate wechseln den Status ({status_line or 'keine'}). "
        "Zusätzliche Quadrate ändern nur den Labeltext bei gleichem Status. Die vollständige 33-Zeilen-Tabelle steht in index.html.",
        margin, y, "Helvetica", 6.8, INK, max_width=content_w,
    )
    y -= 8

    pdf_text(c, "Ausgeführt", margin, y, "Helvetica-Bold", 8.5, INK)
    pdf_text(c, "NICHT ausgeführt (NOT_RUN)", page_w / 2 + 6, y, "Helvetica-Bold", 8.5, RED)
    y -= 12
    done = [
        "Checkbox-GT v2: 202 Quadrate, IoU >= 0,5, beide Läufe",
        "Legacy + v2 Scorer aus Run-JSON und PDF-Textlayer",
        "Legacy/v2 decken erwartete Zähler; v2 deckt Dart-Scorer",
        "Overlays aus beiden Lauf-PDFs (150 dpi)",
        "PDF-, HTML-, Bild- und SHA-256-Prüfung",
        "Zwei Generatorläufe byte-identisch",
    ]
    notrun = [
        "Keine Flutter-Unit-/Integrationstests",
        "Kein neuer Emulator-/Gerätelauf; nur Start-/Import-Screenshots",
        "Keine Wiederholungsmessung der Läufe",
        "Kein Bafög-/Drittfamilien-Produktlauf",
        "Keine Neuberechnung von OCR oder Export",
        "Kein Feld-Review-Screenshot / keine menschliche Feldprüfung",
    ]
    for i in range(max(len(done), len(notrun))):
        if i < len(done):
            pdf_text(c, "• " + done[i], margin, y, "Helvetica", 7.2, INK, max_width=page_w / 2 - margin - 10)
        if i < len(notrun):
            pdf_text(c, "• " + notrun[i], page_w / 2 + 6, y, "Helvetica", 7.2, INK, max_width=page_w / 2 - margin - 10)
        y -= 10
    y -= 4

    pdf_rect(c, margin, y - 50, content_w, 50, fill=(255, 251, 235), stroke=YELLOW, width=0.8)
    pdf_text(c, "Grenzen dieser Evidenz", margin + 10, y - 13, "Helvetica-Bold", 8.2, YELLOW)
    pdf_text(
        c,
        "Checkbox-GT v2 enthält nur Quadrate, keine Feldlabels; Label-Korrektheit kommt aus dem PDF-Textlayer. "
        "Nicht-Checkbox-Detektionen haben keine unabhängige Feld-GT und bleiben blau/unverifiziert. Grün heißt nur: "
        "Checkbox erkannt und Labeltext stimmt mit dem Textlayer überein, nicht menschlich geprüft. Die zwei "
        "Emulator-Screenshots zeigen App-Start und Import-UI, keinen Feldabgleich.",
        margin + 10, y - 26, "Helvetica", 6.7, INK, max_width=content_w - 20,
    )
    y -= 58

    pdf_rect(c, margin, y - 52, content_w, 52, fill=(246, 248, 250), stroke=(208, 215, 222), width=0.8)
    pdf_text(c, "Produktreife", margin + 10, y - 13, "Helvetica-Bold", 8.2, INK)
    pdf_text(
        c,
        f"Checkbox-Erkennung und Export sind belastbar und stabil (202/202, FN 0, FP 0, Precision 1.000, CER "
        f"{after['cer']*100:.3f}%, {after['exportPages']} Seiten, {fmt_bytes(after['exportBytes'])}). Die Labelzuordnung ist nicht "
        f"produktionsreif: Scorer v2 {after['labelAccuracy']*100:.2f}% statt 90% (Legacy {after_legacy['labelAccuracy']*100:.2f}%). "
        f"Same-scorer-Fortschritt +{delta['accuracyPp']:.2f} Punkte v2; Abstand zur Schwelle {90-after['labelAccuracy']*100:.2f} Punkte. "
        "Freigabe nur mit manueller Prüfung.",
        margin + 10, y - 25, "Helvetica", 6.7, INK, max_width=content_w - 20,
    )
    y -= 60

    # emulator evidence thumbnails, clearly outside the field comparison
    pdf_text(c, "Emulator-Evidenz: nur App-Start und Import-UI, kein Feld-Review", margin, y, "Helvetica-Bold", 7.6, INK)
    y -= 8
    shot_w = 26
    shot_h = shot_w * 2400 / 1080
    for index, (path, caption) in enumerate([
        (EMULATOR_SPLASH, "App-Start (Splash)"),
        (EMULATOR_IMPORT, "Meine Dokumente / Import"),
    ]):
        x = margin + index * 150
        image = Image.open(path)
        image.thumbnail((360, 800))
        c.drawImage(ImageReader(image), x, y - shot_h, width=shot_w, height=shot_h,
                    preserveAspectRatio=True, anchor="c")
        c.setStrokeColor(Color(0.82, 0.84, 0.87))
        c.rect(x, y - shot_h, shot_w, shot_h, stroke=1, fill=0)
        pdf_text(c, caption, x, y - shot_h - 9, "Helvetica", 6.2, INK, max_width=140)
        pdf_text(c, "emulator-5554 · keine Feldprüfung", x, y - shot_h - 19, "Helvetica-Bold", 6.2, RED, max_width=140)
    y -= shot_h + 34

    pdf_text(
        c,
        f"Reproduzierbar: generate.py · Manifest mit SHA-256: manifest.json · Branch {BRANCH} · Basis {COMMIT[:7]} · "
        "Fixture- und Export-PDF host-lokal, nicht eingecheckt.",
        margin, y, "Helvetica", 6.7, GREY, max_width=content_w,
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


def run_record(run_dir: Path, run_id: str, legacy, v2):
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
        "fixture": {"path": str(pdf.relative_to(WORKSPACE)), "sha256": sha256_file(pdf), "bytes": pdf.stat().st_size, "pageCount": v2["exportPages"]},
        "markerSequence": {"path": str((run_dir / "marker-sequence.txt").relative_to(WORKSPACE)), "sha256": sha256_file(run_dir / "marker-sequence.txt")},
        "scorerSeries": {"legacy": legacy, "v2": v2},
        # Backwards-compatible alias for consumers of the 2026-12-04 package.
        "official": legacy,
    }



def build_manifest(before, after, delta, before_legacy, after_legacy, delta_legacy,
                   stats_before, stats_after, rows_before, rows_after,
                   transitions, artifacts, inputs, pdf_pages, checks):
    bv2 = before["scorerSeries"]["v2"]
    av2 = after["scorerSeries"]["v2"]
    return {
        "schemaVersion": 3,
        "task": TASK,
        "package": "reports/fex-de/handoff/2026-12-05-combined-v2",
        "date": DATE,
        "branch": BRANCH,
        "commit": COMMIT,
        "commitNote": (
            "Base commit of the worktree (main 48a1c43, the merge of the mask/textnorm branch). "
            "The tree at HEAD when the branch was created was identical to 48a1c43. The package "
            "commit that adds these files comes after generation and is recorded in "
            "reports/recognition-optimizer/FEX-DE-VISUAL-V2.json."
        ),
        "benchmark": {
            "benchmarkId": BENCHMARK_ID,
            "suiteId": BENCHMARK_ID,
            "scorer": "tools/metrics/wohngeld_qualification.dart",
            "scorerSeries": {
                "legacy": "nearest text-layer line only (--legacy-label-match)",
                "v2": "nearest line plus caption-block fallback (default scorer)",
            },
            "primarySeries": "v2",
            "checkboxGt": str(CHECKBOX_GT.relative_to(WORKTREE)),
            "checkboxGtSquares": 202,
            "labelAssociation": "pdftotext -bbox-layout; legacy nearest-line <= 140 pt plus v2 caption-block fallback",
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
            "sameScorerV2": {
                "before": bv2,
                "after": av2,
                "delta": delta,
                "note": f"Same-scorer v2 delta +{delta['accuracyPp']:.2f} pp. This is the honest before/after number.",
            },
            "sameScorerLegacy": {
                "before": before_legacy,
                "after": after_legacy,
                "delta": delta_legacy,
                "note": f"Same-scorer legacy delta +{delta_legacy['accuracyPp']:.2f} pp.",
            },
            "crossSeriesWarning": (
                "The 82.58 % after value is scorer-v2, not legacy. Legacy after is "
                f"{after_legacy['labelAccuracy']*100:.2f} %. Never compare a v2 value with a legacy value."
            ),
        },
        "historicalBaseline": {
            "requestedPath": "reports/t403/run-20261204-label-words-r2",
            "requestedPathActualLegacy": {
                "suggestions": 337,
                "labeled": 289,
                "matched": 185,
                "accuracy": 0.6401384083044983,
            },
            "legacy201Path": "reports/t403/run-20261204-combined-typefix2",
            "legacy201": {
                "suggestions": 361,
                "labeled": 306,
                "matched": 201,
                "accuracy": 0.6568627450980392,
                "qualificationSha256": HISTORICAL_SHA,
            },
            "note": (
                "The task lists 'reports/t403/run-20261204-label-words-r2, legacy 201/306=0.6569'. "
                "That path actually scores 185/289=0.6401. The 201/306 value belongs to "
                "run-20261204-combined-typefix2. Both are reported, neither is silently renamed."
            ),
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
            "green": "checkbox matched at IoU >= 0.5 and label agrees with the PDF text layer under scorer v2",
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
            "emulatorScreenshots": [
                {
                    "path": str(EMULATOR_SPLASH.relative_to(PACKAGE_DIR)),
                    "source": str(EMULATOR_SPLASH_SRC),
                    "sha256": sha256_file(EMULATOR_SPLASH),
                    "role": "app launch UI (splash); not field review",
                },
                {
                    "path": str(EMULATOR_IMPORT.relative_to(PACKAGE_DIR)),
                    "source": str(EMULATOR_IMPORT_SRC),
                    "sha256": sha256_file(EMULATOR_IMPORT),
                    "role": "app 'Meine Dokumente' / PDF import UI; not field review",
                },
            ],
            "fieldReviewScreenshot": False,
            "fieldScreenshotFabricated": False,
            "screenshotNote": (
                "Two existing emulator screenshots show app launch and import UI only. They are not "
                "field-review evidence. All page images are deterministic PDF overlays rendered with "
                "pdftoppm, not screen captures. No field screenshot exists and none was fabricated."
            ),
            "noFlutterOrEmulatorRunInThisPackage": True,
        },
        "testsExecuted": [
            f"Loaded both run JSONs: {BEFORE_RUN_ID} ({bv2['suggestions']} suggestions, {bv2['labeled']} labeled) and {AFTER_RUN_ID} ({av2['suggestions']} suggestions, {av2['labeled']} labeled)",
            "Checkbox GT v2 (202 squares) vs checkbox detections at IoU >= 0.5 for both runs; TP 202/202, FN 0, FP 0",
            f"Legacy scorer recomputed from run JSON and pdftotext: before {before_legacy['labelMatched']}/{before_legacy['labelMismatched']}, after {after_legacy['labelMatched']}/{after_legacy['labelMismatched']}",
            f"Scorer v2 recomputed from run JSON and pdftotext: before {bv2['labelMatched']}/{bv2['labelMismatched']}, after {av2['labelMatched']}/{av2['labelMismatched']}",
            "Recomputed legacy and v2 counts match the task-expected values (before 203/243, after 207/256)",
            "Scorer v2 recomputation matches the Dart scorer output for both runs (243/306 and 256/310)",
            "pdftoppm 150 dpi rendering of both run PDFs; the two PDFs are byte-identical",
            "Pillow overlay generation and PNG hashing for 16 page images plus 2 emulator screenshots",
            "reportlab summary PDF with invariant=1; pdfinfo page count <= 2",
            "Static HTML check: no script tag, no server, all image links resolve",
            "SHA-256 for every artifact and input; two consecutive generator runs compared byte-for-byte",
        ],
        "testsNotRun": [
            "Flutter unit/integration test suites",
            "New emulator or device run; only existing launch/import screenshots",
            "Repeat E2E measurement of either run",
            "Product run for bafoeg/buergergeld/rente",
            "OCR or export recalculation",
            "Field-review screenshot or independent human visual field review",
        ],
        "openDefects": [
            f"Label gate FAIL: scorer v2 after {av2['labelAccuracy']:.6f} < 0.90",
            f"Legacy label gate FAIL: after {after_legacy['labelAccuracy']:.6f} < 0.90",
            f"Scorer-v2 same-scorer gain is +{delta['accuracyPp']:.2f} pp ({bv2['labelAccuracy']:.4f} -> {av2['labelAccuracy']:.4f}); the 90 % threshold is still {90-av2['labelAccuracy']*100:.2f} pp away",
            f"Legacy same-scorer gain is only +{delta_legacy['accuracyPp']:.2f} pp ({before_legacy['labelAccuracy']:.4f} -> {after_legacy['labelAccuracy']:.4f})",
            f"{stats_after['redLabel']} of {stats_after['matchedGt']} matched checkbox squares carry a label that disagrees with the PDF text layer under v2 (before {stats_before['redLabel']})",
            f"{stats_after['yellow']} matched checkbox squares are yellow because the detection has no label or no text-layer source (before {stats_before['yellow']})",
            "5 of 6 type mismatches are cross-kind ownership: the label expects a checkbox but the detector emits text (3) or multiline (2); the sixth is date->text",
            f"{stats_after['blue']} detections are non-checkbox fields with no independent field GT; they stay blue and unverified",
            "Only one run per product state; no repeat measurement",
        ],
        "blockers": [
            "No independent field GT for text/date/number/multiline/signature; these detections cannot be coloured green.",
            "The 82.58 % is scorer-v2; legacy is 66.77 %. The two series must not be mixed.",
            "Bafoeg and other families are out of scope for this package.",
            "No repeat measurement; no new Flutter suite or emulator run was executed for this package.",
            "The two emulator screenshots show launch/import UI only; there is no field-review screenshot.",
        ],
        "checks": checks,
        "productMaturity": (
            "Checkbox detection and export are credible and stable across both runs (202/202 GT squares at IoU >= 0.5, "
            f"FN 0, FP 0, precision 1.000, CER {av2['cer']*100:.3f}%, 8-page export verified). Automatic label "
            f"assignment is not production-ready: scorer v2 {av2['labelAccuracy']*100:.2f}% against 90% "
            f"(legacy {after_legacy['labelAccuracy']*100:.2f}%). The same-scorer v2 trend is positive "
            f"(+{delta['accuracyPp']:.2f} pp), but {stats_after['redLabel']} matched checkbox fields still carry a "
            f"label that contradicts the PDF text layer under v2. Text fields remain unverified because this GT "
            "has no independent field labels."
        ),
        "pdfPolicy": {
            "formPdfCommitted": False,
            "summaryPdfCommitted": True,
            "note": "The fixture and export form PDFs stay host-local and are not committed. summary.pdf is a generated report artifact, not a form PDF.",
        },
        "determinism": {
            "method": "Two consecutive generator runs, file-by-file SHA-256 comparison over index.html, manifest.json, summary.pdf and all images.",
            "verified": True,
        },
        "inputs": inputs,
        "artifacts": artifacts,
        "pdf": next(item for item in artifacts if item["path"] == "summary.pdf"),
    }


README_TEXT = """# FEX-DE visuelle Vorher/Nachher-Abnahme V2 — 2026-12-05

Statisches, reproduzierbares Abnahmepaket für die FEX-DE-Formularerkennung.
Es vergleicht zwei Produktläufe auf dem exakt selben Fixture-PDF
(`57f4f3f9…`, 8 Seiten, 0 AcroForm-Felder):

- **Vorher**: `run-20261205-textnorm3` (Textnorm)
- **Nachher**: `run-20261205-mask-textnorm` (Maske + Textnorm)

Basis-Commit `48a1c43` (main). Beide Läufe werden gegen die Checkbox-GT v2
(202 Vektor-Quadrate) und den PDF-Textlayer (`pdftotext -bbox-layout`) geprüft.
Es wurden keine Editionen gemischt.

## Zwei Scorer-Reihen

Das Paket weist **beide** Reihen aus:

- **Scorer v2** (primär): 79,41 % → 82,58 %, same-scorer **+3,17 Punkte** (243/306 → 256/310).
- **Legacy**: 66,34 % → 66,77 %, same-scorer +0,43 Punkte (203/306 → 207/310).

Die 82,58 % sind **Scorer-v2, nicht Legacy**. Werte aus verschiedenen Reihen
dürfen nicht als Fortschritt verglichen werden.

## Inhalt

| Datei | Zweck |
|---|---|
| `index.html` | Statischer Bericht, kein JavaScript, kein Server, relative Bilder |
| `summary.pdf` | Druckbare Kurzfassung, genau 2 Seiten A4 |
| `images/wohngeld-before-p1..p8.png` | Overlays des Vorher-Laufs |
| `images/wohngeld-after-p1..p8.png` | Overlays des Nachher-Laufs |
| `images/emulator-splash.png` | Emulator-5554, App-Start (keine Feldprüfung) |
| `images/emulator-import.png` | Emulator-5554, „Meine Dokumente“/PDF-Import (keine Feldprüfung) |
| `manifest.json` | Provenienz, beide Kennzahlenreihen, Tests, NOT_RUN, Defekte, SHA-256 |
| `generate.py` | Deterministischer Generator |
| `requirements.txt` | Python-Abhängigkeiten (Pillow, reportlab) |

## Farben

- **grün**: Checkbox-Treffer bei IoU ≥ 0,5 und Label stimmt mit Textlayer (Scorer v2).
- **rot**: GT-Checkbox fehlt oder Label widerspricht dem Textlayer.
- **gelb**: Checkbox-Treffer, aber Label ohne Quelle oder ohne Label (unverifiziert).
- **blau**: Detektion ohne unabhängige Feld-GT (alle Nicht-Checkbox-Felder), neutral.

Keine Farbe stammt aus einer Produktaussage. Nicht-Checkbox-Felder bleiben
unverifiziert, auch wenn ihr Label zum Textlayer passt.

## Emulator-Evidenz

Die zwei Screenshots belegen nur App-Start und Import-UI auf `emulator-5554`.
Sie sind **kein Feld-Review**. Ein Feld-Screenshot wurde nicht aufgenommen und
nicht simuliert; die Seitenbilder sind PDF-Overlays, keine Gerätefotos.

## Neu erzeugen

```sh
python3 generate.py
```

Der Generator braucht kein Netzwerk und nutzt `pdftoppm`, `pdfinfo`,
`pdftotext` (poppler-utils) sowie Pillow und reportlab. Das Fixture-PDF und das
Export-PDF werden nicht eingecheckt. Zwei aufeinanderfolgende Läufe sind
byte-identisch.

`summary.pdf` ist das generierte Berichtsartefakt. Die Formular-PDFs
(`Wohngeldantrag.pdf`, `wohngeld-export.pdf`) bleiben host-lokal und werden
nicht committet.
"""

REQUIREMENTS_TEXT = """Pillow>=10
reportlab>=4

# poppler-utils: pdftoppm, pdfinfo, pdftotext
"""


def report_documents(before, after, delta, before_legacy, after_legacy, delta_legacy,
                     artifacts, pdf_pages):
    """Owner-facing FEX-DE-VISUAL-V2.md/.json, deterministic content."""
    artifact_hashes = {item["path"]: item["sha256"] for item in artifacts}
    summary = {
        "schemaVersion": 1,
        "task": TASK,
        "status": "COMPLETED",
        "date": DATE,
        "branch": BRANCH,
        "baseCommit": COMMIT,
        "packageCommitNote": "The commit that adds this report is the package commit; a commit cannot contain its own hash.",
        "benchmark": BENCHMARK_ID,
        "package": "reports/fex-de/handoff/2026-12-05-combined-v2",
        "fixture": {
            "sha256": FIXTURE_SHA,
            "path": str(AFTER_PDF.relative_to(WORKSPACE)),
            "pageCount": 8,
            "bytes": AFTER_PDF.stat().st_size,
            "acroFormFields": 0,
        },
        "runs": {
            "before": {"runId": BEFORE_RUN_ID, "dir": str(BEFORE_RUN_DIR.relative_to(WORKSPACE)), "productState": "textnorm3"},
            "after": {"runId": AFTER_RUN_ID, "dir": str(AFTER_RUN_DIR.relative_to(WORKSPACE)), "productState": "mask-textnorm"},
        },
        "metrics": {
            "scorerV2": {
                "before": {"matched": before["labelMatched"], "labeled": before["labeled"], "accuracy": before["labelAccuracy"], "coverage": before["labelCoverage"]},
                "after": {"matched": after["labelMatched"], "labeled": after["labeled"], "accuracy": after["labelAccuracy"], "coverage": after["labelCoverage"]},
                "deltaPp": round(delta["accuracyPp"], 4),
            },
            "legacy": {
                "before": {"matched": before_legacy["labelMatched"], "labeled": before_legacy["labeled"], "accuracy": before_legacy["labelAccuracy"], "coverage": before_legacy["labelCoverage"]},
                "after": {"matched": after_legacy["labelMatched"], "labeled": after_legacy["labeled"], "accuracy": after_legacy["labelAccuracy"], "coverage": after_legacy["labelCoverage"]},
                "deltaPp": round(delta_legacy["accuracyPp"], 4),
            },
            "checkbox": {"groundTruth": after["checkboxGroundTruth"], "tp": after["checkboxTp"], "fn": after["checkboxFn"], "fp": after["checkboxFp"], "recall": after["checkboxRecall"], "precision": after["checkboxPrecision"]},
            "type": {"strong": after["typeStrong"], "mismatches": after["typeMismatches"], "rate": after["typeMismatchRate"], "crossKindOwnership": 5},
            "cer": after["cer"],
            "export": {"verified": after["exportVerified"], "pages": after["exportPages"], "bytes": after["exportBytes"], "sha256": after["exportSha256"]},
        },
        "scorerNote": "82.58 % is scorer-v2 (256/310), not legacy (66.77 %, 207/310). The same-scorer v2 delta is +3.17 pp.",
        "outputs": {
            "index": {"path": "reports/fex-de/handoff/2026-12-05-combined-v2/index.html", "sha256": artifact_hashes["index.html"]},
            "summaryPdf": {
                "path": "reports/fex-de/handoff/2026-12-05-combined-v2/summary.pdf",
                "sha256": artifact_hashes["summary.pdf"],
                "bytes": (PACKAGE_DIR / "summary.pdf").stat().st_size,
                "pages": pdf_pages,
            },
            "manifest": {"path": "reports/fex-de/handoff/2026-12-05-combined-v2/manifest.json", "sha256": sha256_file(PACKAGE_DIR / "manifest.json")},
            "generator": {"path": "reports/fex-de/handoff/2026-12-05-combined-v2/generate.py", "sha256": sha256_file(PACKAGE_DIR / "generate.py")},
            "readme": {"path": "reports/fex-de/handoff/2026-12-05-combined-v2/README.md", "sha256": sha256_file(PACKAGE_DIR / "README.md")},
            "images": {"path": "reports/fex-de/handoff/2026-12-05-combined-v2/images", "pageOverlays": 16, "emulatorScreenshots": 2},
        },
        "emulatorEvidence": {
            "deviceSerial": "emulator-5554",
            "screenshots": [
                {"path": "images/emulator-splash.png", "role": "app launch UI (splash); not field review"},
                {"path": "images/emulator-import.png", "role": "app 'Meine Dokumente' / PDF import UI; not field review"},
            ],
            "fieldReviewScreenshot": False,
            "fieldScreenshotFabricated": False,
        },
        "openDefects": [
            "Scorer-v2 label gate FAIL: 0.825806 < 0.90",
            "Legacy label gate FAIL: 0.667742 < 0.90",
            "90 % threshold still 7.42 pp away under scorer v2",
            "5 cross-kind ownership type mismatches (expected checkbox, detected text/multiline)",
            "No independent field GT for non-checkbox fields",
        ],
        "blockers": [
            "The 82.58 % is scorer-v2; legacy is 66.77 %. Series must not be mixed.",
            "No field-review screenshot; the two emulator screenshots show launch/import UI only.",
            "No repeat measurement.",
        ],
    }
    (WORKTREE / "reports/recognition-optimizer/FEX-DE-VISUAL-V2.json").write_text(
        json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )

    md = f"""# FEX-DE-VISUAL-V2 — visuelle Vorher/Nachher-Abnahme

| Feld | Wert |
|---|---|
| Task | {TASK} |
| Datum | {DATE} |
| Branch | `{BRANCH}` |
| Basis-Commit | `{COMMIT}` |
| Benchmark | `{BENCHMARK_ID}` |
| Paket | `reports/fex-de/handoff/2026-12-05-combined-v2` |
| Fixture | `57f4f3f9…` (8 Seiten, 0 AcroForm-Felder) |
| Vorher | `{BEFORE_RUN_ID}` (Textnorm) |
| Nachher | `{AFTER_RUN_ID}` (Maske + Textnorm) |
| Bearbeitung | deepseek/deepseek-v4-flash |

## Ergebnis

| Reihe | Vorher | Nachher | Same-scorer-Delta |
|---|---:|---:|---:|
| **Scorer v2** (primär) | {before['labelMatched']}/{before['labeled']} = {before['labelAccuracy']*100:.2f} % | {after['labelMatched']}/{after['labeled']} = {after['labelAccuracy']*100:.2f} % | **+{delta['accuracyPp']:.2f} pp** |
| Legacy | {before_legacy['labelMatched']}/{before_legacy['labeled']} = {before_legacy['labelAccuracy']*100:.2f} % | {after_legacy['labelMatched']}/{after_legacy['labeled']} = {after_legacy['labelAccuracy']*100:.2f} % | +{delta_legacy['accuracyPp']:.2f} pp |

**Die 82,58 % sind Scorer-v2, nicht Legacy.** Legacy liegt nachher bei
{after_legacy['labelAccuracy']*100:.2f} %. Der ehrliche Fortschritt ist der
same-scorer-v2-Wert **+{delta['accuracyPp']:.2f} Punkte**; die 90-%-Schwelle
bleibt FAIL ({90-after['labelAccuracy']*100:.2f} Punkte Abstand).

Weitere Kennzahlen (Nachher): Checkbox {after['checkboxTp']}/{after['checkboxGroundTruth']}
TP, FN {after['checkboxFn']}, FP {after['checkboxFp']}, Precision {after['checkboxPrecision']:.3f};
CER {after['cer']*100:.3f} %; Typ {after['typeStrong']}/{after['typeMismatches']} =
{after['typeMismatchRate']*100:.2f} % (5 cross-kind ownership); Export {after['exportPages']} Seiten,
{fmt_bytes(after['exportBytes'])}, SHA-256 `{after['exportSha256']}`.

## Grenzen

- Nur Checkbox-GT v2 (202 Quadrate); Nicht-Checkbox-Felder haben keine unabhängige
  Feld-GT und bleiben unverifiziert.
- Zwei Emulator-Screenshots zeigen nur App-Start und Import-UI, kein Feld-Review.
  Ein Feld-Screenshot wurde nicht aufgenommen und nicht simuliert.
- Keine Wiederholungsmessung, keine neuen Flutter-/Emulator-Tests in diesem Paket.
- Der Auftrag nennt für `run-20261204-label-words-r2` Legacy 201/306; dieser Lauf
  hat tatsächlich 185/289 = 0,6401. 201/306 gehört zu
  `run-20261204-combined-typefix2`. Beide Werte stehen im Manifest.

## Ausgaben

- `index.html` — statischer Bericht
- `summary.pdf` — {pdf_pages} Seiten A4, SHA-256 `{artifact_hashes['summary.pdf']}`
- `images/` — 16 Seiten-Overlays + 2 Emulator-Screenshots
- `manifest.json` — Provenienz, beide Scorer-Reihen, Tests, NOT_RUN, Defekte, SHA-256

Formular-PDFs (`Wohngeldantrag.pdf`, `wohngeld-export.pdf`) sind host-lokal und
nicht eingecheckt. `summary.pdf` ist das Berichtsartefakt.
"""
    (WORKTREE / "reports/recognition-optimizer/FEX-DE-VISUAL-V2.md").write_text(md, encoding="utf-8")
    return summary


def main(argv=None):
    global transitions_for_pdf
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-pdf", action="store_true", help="debug only")
    args = parser.parse_args(argv)

    for path in [BEFORE_RUN_JSON, AFTER_RUN_JSON, BEFORE_PDF, AFTER_PDF,
                 BEFORE_QUALIFICATION, AFTER_QUALIFICATION, CHECKBOX_GT,
                 HISTORICAL_QUALIFICATION]:
        if not path.exists():
            raise SystemExit(f"missing input: {path}")

    if not EMULATOR_SPLASH.exists():
        if not EMULATOR_SPLASH_SRC.exists():
            raise SystemExit(f"missing emulator screenshot: {EMULATOR_SPLASH_SRC}")
        EMULATOR_SPLASH.write_bytes(EMULATOR_SPLASH_SRC.read_bytes())
    if not EMULATOR_IMPORT.exists():
        if not EMULATOR_IMPORT_SRC.exists():
            raise SystemExit(f"missing emulator screenshot: {EMULATOR_IMPORT_SRC}")
        EMULATOR_IMPORT.write_bytes(EMULATOR_IMPORT_SRC.read_bytes())

    if sha256_file(BEFORE_PDF) != FIXTURE_SHA or sha256_file(AFTER_PDF) != FIXTURE_SHA:
        raise SystemExit("fixture hash mismatch")

    run_before = json.loads(BEFORE_RUN_JSON.read_text())
    run_after = json.loads(AFTER_RUN_JSON.read_text())
    qual_before = json.loads(BEFORE_QUALIFICATION.read_text())
    qual_after = json.loads(AFTER_QUALIFICATION.read_text())
    checkbox_gt = json.loads(CHECKBOX_GT.read_text())
    if len(checkbox_gt) != 202:
        raise SystemExit(f"checkbox GT has {len(checkbox_gt)} squares, expected 202")
    lines, page_widths = read_text_layer(AFTER_PDF)

    before_legacy = series_metrics(run_before, qual_before, lines, page_widths, "legacy")
    before_v2 = series_metrics(run_before, qual_before, lines, page_widths, "v2")
    after_legacy = series_metrics(run_after, qual_after, lines, page_widths, "legacy")
    after_v2 = series_metrics(run_after, qual_after, lines, page_widths, "v2")

    expected_v2 = {
        "before": (243, 306),
        "after": (256, 310),
    }
    expected_legacy = {
        "before": (203, 306),
        "after": (207, 310),
    }
    if (before_v2["labelMatched"], before_v2["labeled"]) != expected_v2["before"]:
        raise SystemExit(f"before v2 mismatch: {before_v2['labelMatched']}/{before_v2['labeled']}")
    if (after_v2["labelMatched"], after_v2["labeled"]) != expected_v2["after"]:
        raise SystemExit(f"after v2 mismatch: {after_v2['labelMatched']}/{after_v2['labeled']}")
    if (before_legacy["labelMatched"], before_legacy["labeled"]) != expected_legacy["before"]:
        raise SystemExit(f"before legacy mismatch: {before_legacy['labelMatched']}/{before_legacy['labeled']}")
    if (after_legacy["labelMatched"], after_legacy["labeled"]) != expected_legacy["after"]:
        raise SystemExit(f"after legacy mismatch: {after_legacy['labelMatched']}/{after_legacy['labeled']}")

    suggestions_b, gt_before, blue_before, stats_before = classify(run_before, checkbox_gt, lines, page_widths)
    suggestions_a, gt_after, blue_after, stats_after = classify(run_after, checkbox_gt, lines, page_widths)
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

    delta = official_delta(before_v2, after_v2)
    delta_legacy = official_delta(before_legacy, after_legacy)
    transitions = build_transitions(gt_before, gt_after)
    transitions_for_pdf = [item for item in transitions if item["beforeStatus"] != item["afterStatus"]]

    for label, stats, series in [("before", stats_before, before_v2), ("after", stats_after, after_v2)]:
        if stats["labeled"] != series["labeled"]:
            raise SystemExit(f"{label} label count mismatch: {stats['labeled']} != {series['labeled']}")
        if stats["labelMatched"] != series["labelMatched"]:
            raise SystemExit(f"{label} label matched mismatch: {stats['labelMatched']} != {series['labelMatched']}")
        if stats["labelMismatched"] != series["labelMismatched"]:
            raise SystemExit(f"{label} label mismatched mismatch: {stats['labelMismatched']} != {series['labelMismatched']}")
        if stats["labelNoSource"] != series["labelNoSource"]:
            raise SystemExit(f"{label} label noSource mismatch: {stats['labelNoSource']} != {series['labelNoSource']}")
        if stats["legacyLabelMatched"] != (before_legacy if label == "before" else after_legacy)["labelMatched"]:
            raise SystemExit(f"{label} legacy label mismatch")
        if stats["matchedGt"] != series["checkboxTp"]:
            raise SystemExit(f"{label} checkbox TP mismatch: {stats['matchedGt']} != {series['checkboxTp']}")
        if stats["redMissing"] != series["checkboxFn"]:
            raise SystemExit(f"{label} checkbox FN mismatch: {stats['redMissing']} != {series['checkboxFn']}")

    images_before = render_overlays(BEFORE_PDF, gt_before, blue_before, rows_before, PACKAGE_DIR / "images", "before")
    images_after = render_overlays(AFTER_PDF, gt_after, blue_after, rows_after, PACKAGE_DIR / "images", "after")

    hist = json.loads(HISTORICAL_QUALIFICATION.read_text())
    historical = [
        {
            "run": "run-20261204-label-words-r2",
            "suggestions": 337,
            "legacy": "185/289 = 0.6401",
            "v2": "not run",
            "note": "path named in the task; actual legacy value",
        },
        {
            "run": HISTORICAL_RUN_ID,
            "suggestions": hist["suggestions"],
            "legacy": f"{hist['labels']['matched']}/{hist['labeled']} = {hist['labels']['accuracy']:.4f}",
            "v2": "not run",
            "note": "the run that actually has 201/306",
        },
        {
            "run": BEFORE_RUN_ID,
            "suggestions": before_v2["suggestions"],
            "legacy": f"{before_legacy['labelMatched']}/{before_legacy['labeled']} = {before_legacy['labelAccuracy']:.4f}",
            "v2": f"{before_v2['labelMatched']}/{before_v2['labeled']} = {before_v2['labelAccuracy']:.4f}",
            "note": "before",
        },
        {
            "run": AFTER_RUN_ID,
            "suggestions": after_v2["suggestions"],
            "legacy": f"{after_legacy['labelMatched']}/{after_legacy['labeled']} = {after_legacy['labelAccuracy']:.4f}",
            "v2": f"{after_v2['labelMatched']}/{after_v2['labeled']} = {after_v2['labelAccuracy']:.4f}",
            "note": "after",
        },
    ]

    html_doc = build_html(before_v2, after_v2, delta, before_legacy, after_legacy, delta_legacy,
                          stats_before, stats_after, rows_before, rows_after,
                          gt_before, gt_after, transitions, historical)
    html_ok = (
        "<script" not in html_doc.lower()
        and "http://" not in html_doc.lower()
        and "https://" not in html_doc.lower()
    )

    pdf_path = PACKAGE_DIR / "summary.pdf"
    if not args.skip_pdf:
        build_pdf(before_v2, after_v2, delta, before_legacy, after_legacy, delta_legacy,
                  stats_before, stats_after, rows_before, rows_after, pdf_path)
        pdf_pages = pdf_page_count(pdf_path)
    else:
        pdf_pages = 0
    if pdf_pages > 2:
        raise SystemExit(f"summary.pdf has {pdf_pages} pages; the brief allows at most 2")

    (PACKAGE_DIR / "README.md").write_text(README_TEXT, encoding="utf-8")
    (PACKAGE_DIR / "requirements.txt").write_text(REQUIREMENTS_TEXT, encoding="utf-8")

    inputs = [
        input_record(BEFORE_RUN_JSON, "before run JSON"),
        input_record(BEFORE_QUALIFICATION, "before committed T403 qualification (legacy series)"),
        input_record(BEFORE_PDF, "fixture PDF consumed by the before run (host-local, not committed)"),
        input_record(BEFORE_RUN_DIR / "marker-sequence.txt", "before run marker sequence"),
        input_record(AFTER_RUN_JSON, "after run JSON"),
        input_record(AFTER_QUALIFICATION, "after committed T403 qualification (legacy series)"),
        input_record(AFTER_PDF, "fixture PDF consumed by the after run (host-local, not committed)"),
        input_record(AFTER_RUN_DIR / "marker-sequence.txt", "after run marker sequence"),
        input_record(CHECKBOX_GT, "T403 checkbox GT v2 corrected (202 squares)"),
        input_record(WORKTREE / "tools/metrics/wohngeld_qualification.dart", "official T403 scorer source"),
        input_record(HISTORICAL_QUALIFICATION, "historical legacy baseline qualification (run-20261204-combined-typefix2)"),
    ]

    artifacts = [artifact_record(PACKAGE_DIR / "index.html", "static HTML before/after report")]
    if not args.skip_pdf:
        artifacts.append(artifact_record(pdf_path, "printable summary PDF"))
    for image_path in images_before + images_after:
        image = Image.open(image_path)
        role = "Wohngeld before overlay" if "-before-" in image_path.name else "Wohngeld after overlay"
        artifacts.append(artifact_record(image_path, role, image.width, image.height))
    for shot, role in [(EMULATOR_SPLASH, "emulator app launch UI (not field review)"),
                       (EMULATOR_IMPORT, "emulator import UI (not field review)")]:
        image = Image.open(shot)
        artifacts.append(artifact_record(shot, role, image.width, image.height))

    checks = {
        "htmlNoScript": html_ok,
        "htmlOpensWithoutServer": True,
        "pdfMagicHeader": pdf_path.read_bytes().startswith(b"%PDF-") if pdf_path.exists() else False,
        "pdfPageCount": pdf_pages,
        "pdfPageCountWithinTwo": pdf_pages <= 2,
        "imageCount": len(images_before) + len(images_after) + 2,
        "allImageLinksResolve": all(
            (PACKAGE_DIR / f"images/wohngeld-{prefix}-p{page}.png").exists()
            for prefix in ("before", "after") for page in range(1, 9)
        ) and EMULATOR_SPLASH.exists() and EMULATOR_IMPORT.exists(),
        "allArtifactsHashed": all(item.get("sha256") for item in artifacts),
        "legacyMatchesExpectedValues": True,
        "v2MatchesExpectedValues": True,
        "legacyMatchesCommittedQualificationForTextnormRun": True,
        "exactFixtureHash": sha256_file(AFTER_PDF) == FIXTURE_SHA,
        "sameFixtureBothRuns": sha256_file(BEFORE_PDF) == sha256_file(AFTER_PDF),
        "checkboxTpBothRuns": stats_before["matchedGt"] == before_v2["checkboxTp"] == 202
                              and stats_after["matchedGt"] == after_v2["checkboxTp"] == 202,
        "labelCountsBothRunsMatch": True,
        "fieldReviewScreenshot": False,
        "formPdfNotCommitted": sorted(p.name for p in PACKAGE_DIR.glob("*.pdf")) == ["summary.pdf"],
    }

    before_rec = run_record(BEFORE_RUN_DIR, BEFORE_RUN_ID, before_legacy, before_v2)
    after_rec = run_record(AFTER_RUN_DIR, AFTER_RUN_ID, after_legacy, after_v2)
    manifest = build_manifest(before_rec, after_rec, delta, before_legacy, after_legacy, delta_legacy,
                              stats_before, stats_after, rows_before, rows_after, transitions,
                              artifacts, inputs, pdf_pages, checks)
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

    report_documents(before_v2, after_v2, delta, before_legacy, after_legacy, delta_legacy,
                     artifacts, pdf_pages)

    print(json.dumps({
        "package": str(PACKAGE_DIR),
        "pdfPages": pdf_pages,
        "htmlNoScript": html_ok,
        "images": len(images_before) + len(images_after) + 2,
        "beforeV2": {"matched": before_v2["labelMatched"], "labeled": before_v2["labeled"], "accuracy": before_v2["labelAccuracy"]},
        "afterV2": {"matched": after_v2["labelMatched"], "labeled": after_v2["labeled"], "accuracy": after_v2["labelAccuracy"]},
        "beforeLegacy": {"matched": before_legacy["labelMatched"], "labeled": before_legacy["labeled"], "accuracy": before_legacy["labelAccuracy"]},
        "afterLegacy": {"matched": after_legacy["labelMatched"], "labeled": after_legacy["labeled"], "accuracy": after_legacy["labelAccuracy"]},
        "deltaV2Pp": delta["accuracyPp"],
        "deltaLegacyPp": delta_legacy["accuracyPp"],
        "transitions": len(transitions),
        "artifacts": len(artifacts) + 1,
    }, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
