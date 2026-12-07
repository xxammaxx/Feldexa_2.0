#!/usr/bin/env python3
"""Combined guarded label/type lab for T403 (task label-combine, 2026-12-07).

Evidence only. Reads the product run, the v3 reference and the PDF text layer;
applies four guarded rule families to the *product labels/types* and measures
the result against (a) the official wohngeld qualification scorer association
(Dart port, reproduced exactly), and (b) the official field-GT one-to-one
IoU>=0.5 label comparator, plus v3 type accuracy and the strong-type gate.

Rule families
  A  sibling / foreign-caption ownership override   (label_inventory_lab.py)
  B  table-column caption stack + guidance header    (cluster-page68-lab.py)
  C  clean-text / OCR option-line hygiene            (cluster page-6 + general)
  D  gate-safe type rules R8 + measurement, plus the stacked-fragment anchor
     (field-type errors lab, measured subset)

No product code, scorer, ground truth or threshold is modified. The source
labs this script reuses are copied next to it:
  reports/fex-de/label-combine/source-label-inventory-lab.py
  reports/fex-de/label-combine/source-type-errors.py
The recognition_optimizer package (tools/research/recognition_optimizer) is
imported for the table-block/header model only; it is not changed.

Usage (run with the recognition_optimizer venv):
  <venv>/bin/python reports/fex-de/2026-12-07-label-combine-lab.py \
    --run reports/t403/run-20261206-main-e2e-501/wohngeld-run.json \
    --gt  reports/t403/lab-fex-de-textmissing/field-gt-v3.json \
    --pdf reports/t403/run-20261206-main-e2e-501/Wohngeldantrag.pdf \
    --out reports/fex-de/2026-12-07-label-combine.json \
    --candidate-dir reports/fex-de/label-combine
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import importlib.util
import json
import math
import re
import sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
COMBINE = HERE / "label-combine"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


INV = _load("source_label_inventory_lab", COMBINE / "source-label-inventory-lab.py")
TY = _load("source_type_errors", COMBINE / "source-type-errors.py")

# --------------------------------------------------------------- text helpers
def d_fold(value):
    return str(value or "").lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")


def d_norm(value):
    text = d_fold(value)
    out = []
    for ch in text:
        code = ord(ch)
        if code == 0xAD:
            continue
        if (0xE000 <= code <= 0xF8FF) or code == 0x2022:
            out.append(" ")
            continue
        out.append(ch)
    return re.sub(r"\s+", " ", "".join(out)).strip()


def d_alnum(value):
    return re.sub(r"[^a-z0-9]+", "", d_fold(value))


def d_lev(a, b):
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def ocr_variant(a, b):
    """Same printed option, differing by one OCR glyph / punctuation."""
    A, B = d_alnum(a), d_alnum(b)
    if not A or not B:
        return False
    if A == B:
        return True
    if len(A) > 1 and A[1:] == B:
        return True
    if len(B) > 1 and B[1:] == A:
        return True
    return d_lev(A, B) <= max(2, round(0.12 * max(len(A), len(B))))


def short_option(text):
    t = (text or "").strip()
    if not t or len(t) > 90 or t.endswith("-"):
        return False
    if re.search(r"[?!;:]", t):
        return False
    return len(t.split()) <= 8


KNOWN_OPTION = {"ja", "nein", "k.a.", "k.a", "ka", "weiblich", "maennlich", "männlich", "divers"}

# ------------------------------------------------- Dart qualification port
VALUE_TOKENS = {"ja", "nein", "m 2", "m2", "euro", "cent", "k a", "k.a.", "k.a", "21"}
NON_OPTION = {"m 2", "m2", "euro", "cent"}


def _non_option(line):
    text = d_norm(line["text"])
    if not text or text in NON_OPTION:
        return True
    return bool(re.fullmatch(r"[0-9 .,;:()\-]+", text))


def _is_value(line):
    text = d_norm(line["text"])
    return not text or text in VALUE_TOKENS or _non_option(line)


def _is_group(line, page_width):
    return page_width > 0 and (line["x1"] - line["x0"]) > 0.4 * page_width


def _inside(field, line):
    return (line["x1"] > field["x0"] + 2 and line["x0"] < field["x1"] - 2
            and line["y1"] > field["y0"] + 2 and line["y0"] < field["y1"] - 2)


def _same_row(field, line):
    return line["y1"] >= field["y0"] - 2 and line["y0"] <= field["y1"] + 2


def _above_aligned(field, line):
    return line["y1"] <= field["y0"] + 4 and line["x1"] >= field["x0"] - 4 and line["x0"] <= field["x1"] + 4


def _left_aligned(field, line):
    return line["x1"] <= field["x0"] + 4 and line["y1"] >= field["y0"] - 4 and line["y0"] <= field["y1"] + 4


def _vertical_gap(field, line):
    return max(0.0, field["y0"] - line["y1"])


def _overlap_area(field, line):
    w = min(field["x1"], line["x1"]) - max(field["x0"], line["x0"])
    h = min(field["y1"], line["y1"]) - max(field["y0"], line["y0"])
    return max(0.0, w) * max(0.0, h)


def _caption_text(block):
    parts = []
    for line in sorted(block, key=lambda l: (l["y0"], l["x0"])):
        text = line["text"].strip()
        if parts and parts[-1].endswith("-"):
            parts[-1] = parts[-1][:-1] + text
        else:
            parts.append(text)
    return " ".join(parts)


def _stack_inline(anchor, inline, page_width):
    stack = [anchor]
    cur = anchor
    while True:
        nxt = [l for l in inline if all(l is not x for x in stack) and abs(l["y0"] - cur["y1"]) <= 6
               and l["x1"] >= cur["x0"] - 4 and l["x0"] <= cur["x1"] + 4
               and not _is_group(l, page_width) and not _is_value(l)]
        if not nxt:
            return stack
        cur = min(nxt, key=lambda l: abs(l["y0"] - cur["y1"]))
        stack.append(cur)


def _stack_up(anchor, lines, page_width):
    stack = [anchor]
    cur = anchor
    while True:
        nxt = [l for l in lines if all(l is not x for x in stack) and l["y1"] <= cur["y0"] + 4
               and 0 <= cur["y0"] - l["y1"] <= 12 and l["x1"] >= cur["x0"] - 4 and l["x0"] <= cur["x1"] + 4
               and not _is_group(l, page_width) and not _is_value(l)]
        if not nxt:
            return stack
        cur = min(nxt, key=lambda l: cur["y0"] - l["y1"])
        stack.append(cur)


def _stack_left(anchor, left, page_width):
    stack = [anchor]
    cur = anchor
    while True:
        nxt = [l for l in left if all(l is not x for x in stack) and l["y1"] <= cur["y0"] + 4
               and 0 <= cur["y0"] - l["y1"] <= 8 and l["x1"] >= cur["x0"] - 4 and l["x0"] <= cur["x1"] + 4
               and not _is_group(l, page_width) and not _is_value(l)]
        if not nxt:
            return stack
        cur = min(nxt, key=lambda l: cur["y0"] - l["y1"])
        stack.append(cur)


def d_caption_block(sug, lines, page_widths):
    """Exact port of wohngeld_qualification.dart _captionBlock."""
    field = sug["_box"]
    page = sug["pageIndex"]
    page_width = page_widths[page]
    page_lines = [l for l in lines if l["page"] == page]
    if sug["proposedType"] == "checkbox":
        row = [l for l in page_lines if _same_row(field, l)]
        right = [l for l in row if l["x0"] >= field["x1"] - 2 and not _is_group(l, page_width) and not _non_option(l)]
        if right:
            return [min(right, key=lambda l: l["x0"] - field["x1"])]
        left = [l for l in row if l["x1"] <= field["x0"] + 2 and not _is_group(l, page_width) and not _non_option(l)]
        if left:
            return [max(left, key=lambda l: l["x1"])]
        return None
    inline = [l for l in page_lines if _inside(field, l) and not _is_value(l) and not _is_group(l, page_width)]
    if inline:
        return _stack_inline(max(inline, key=lambda l: _overlap_area(field, l)), inline, page_width)
    above = [l for l in page_lines if _above_aligned(field, l) and not _is_group(l, page_width) and not _is_value(l)]
    if above:
        anchor = min(above, key=lambda l: _vertical_gap(field, l))
        if _vertical_gap(field, anchor) <= 140:
            return _stack_up(anchor, page_lines, page_width)
    left = [l for l in page_lines if _left_aligned(field, l) and not _is_value(l) and not _is_group(l, page_width)]
    if left:
        return _stack_left(max(left, key=lambda l: l["x1"]), left, page_width)
    return None


def d_label_distance(field, line):
    if (line["y1"] >= field["y0"] - 4 and line["y0"] <= field["y1"] + 4
            and line["x1"] >= field["x0"] - 4 and line["x0"] <= field["x1"] + 4):
        return 0.0
    if line["y1"] <= field["y0"] + 4:
        gy = max(0.0, field["y0"] - line["y1"])
        gx = (field["x0"] - line["x1"]) if line["x1"] < field["x0"] else ((line["x0"] - field["x1"]) if line["x0"] > field["x1"] else 0.0)
        return gy + gx * 0.25
    if line["x1"] <= field["x0"] + 4:
        gx = max(0.0, field["x0"] - line["x1"])
        gy = (field["y0"] - line["y1"]) if line["y1"] < field["y0"] else ((line["y0"] - field["y1"]) if line["y0"] > field["y1"] else 0.0)
        return gx + gy * 0.25
    dx = max(0.0, max(field["x0"] - line["x1"], line["x0"] - field["x1"]))
    dy = max(0.0, max(field["y0"] - line["y1"], line["y0"] - field["y1"]))
    return math.hypot(dx, dy)


def d_nearest(sug, lines):
    best, best_distance = None, float("inf")
    for line in lines:
        if line["page"] != sug["pageIndex"]:
            continue
        distance = d_label_distance(sug["_box"], line)
        if distance < best_distance:
            best, best_distance = line, distance
    return best, best_distance


def d_match(sug, label, lines, page_widths):
    """matched / mismatched / noSource / notLabeled, exactly as the Dart scorer."""
    if label is None:
        return "notLabeled"
    nearest, distance = d_nearest(sug, lines)
    if nearest is None or distance > 140:
        return "noSource"
    folded = d_fold(label).strip()
    source = d_fold(nearest["text"]).strip()
    if source == folded or (len(source) >= 3 and source in folded) or (len(folded) >= 3 and folded in source):
        return "matched"
    page = sug["pageIndex"]
    joined = d_fold(" ".join(
        l["text"] for l in lines
        if l["page"] == page and abs(l["y0"] - nearest["y1"]) < 6
        and l["x0"] <= nearest["x1"] + 4 and l["x1"] >= nearest["x0"] - 4)).strip()
    if joined == folded or (len(joined) >= 3 and joined in folded) or (len(folded) >= 3 and folded in joined):
        return "matched"
    block = d_caption_block(sug, lines, page_widths)
    if block:
        caption = d_norm(_caption_text(block))
        target = d_norm(label)
        if caption and target and caption == target:
            return "matched"
    return "mismatched"

# ----------------------------------------------------------------- rule C
def rule_c_candidates(sugs, lines, page_widths, labels, status):
    """Guarded clean-text / option-line repair.

    Fires only on a suggestion whose current label the official association
    marks `mismatched` (no near printed line and no equal caption block), so a
    repair can never weaken a proximity match. The replacement is the field's
    own printed line / caption block.
    """
    out = {}
    for sug in sugs:
        sid = sug["id"]
        cur = labels.get(sid)
        if cur is None or status[sid] != "mismatched":
            continue
        new, why = None, None
        block = d_caption_block(sug, lines, page_widths)
        capt = _caption_text(block) if block else None
        nearest, distance = d_nearest(sug, lines)
        if sug["proposedType"] == "checkbox":
            option = capt if (capt and short_option(capt)) else None
            if option:
                if ocr_variant(cur, option):
                    new, why = option, "C1_ocr_variant"
                elif len(cur.split()) >= 4 or len(cur) > 25 or cur.strip().endswith("?"):
                    new, why = option, "C5_heading_to_option"
                elif d_norm(cur) in KNOWN_OPTION and d_norm(option) in KNOWN_OPTION and d_norm(cur) != d_norm(option):
                    new, why = option, "C4_option_pair"
                elif "?" in cur and ocr_variant(cur.split("?")[-1], option):
                    new, why = option, "C3_merged_option_tail"
            if new is None and nearest is not None and distance <= 5 and not d_norm(nearest["text"]).endswith("-"):
                if ocr_variant(cur, nearest["text"]) and d_norm(nearest["text"]) != d_norm(cur):
                    new, why = nearest["text"], "C1_ocr_variant_nearest"
        else:
            instruction = bool(re.match(r"^(bitte|\(falls|falls)\b", cur.strip(), re.I))
            if instruction and capt and short_option(capt):
                new, why = capt, "C6_instruction_to_caption"
            if new is None:
                near = sorted((d_label_distance(sug["_box"], l), i) for i, l in enumerate(lines)
                              if l["page"] == sug["pageIndex"])[:6]
                for d, index in near:
                    if d > 25:
                        break
                    line = lines[index]
                    if d_norm(line["text"]) == d_norm(cur) or line["text"].strip().endswith("-"):
                        continue
                    if ocr_variant(cur, line["text"]):
                        new, why = line["text"], "C1_ocr_variant"
                        break
            if new is None and block and len(block) <= 2:
                header_lines = [l["text"].strip() for l in block if d_norm(l["text"]) != d_norm(cur)]
                if header_lines and header_lines[-1].endswith(",") and d_norm(cur) in d_norm(capt):
                    new, why = capt, "C2_caption_stack_completion"
        if new is not None and d_norm(new) != d_norm(cur):
            out[sid] = (new, why)
    return out


# ----------------------------------------------------------------- rule B
UNIT_RE = re.compile(r"^[-–—]?\s*(?:in\s+)?(euro|eur|€|m\s*2|m²)\s*-?$", re.I)
ITEM_RE = re.compile(r"^[-–—•]\s*")
_HEADER_STATE = {"installed": False, "can_continue": None, "column_header_fields": None, "modules": None}


def _header_modules():
    if _HEADER_STATE["modules"] is None:
        import sys as _sys
        root = HERE.parent.parent / "tools" / "research" / "recognition_optimizer"
        _sys.path.insert(0, str(root))
        from recognition_optimizer.assignment import blocks as blocks_mod
        from recognition_optimizer.assignment import global_solver as solver_mod
        from recognition_optimizer.assignment.text import is_heading_like
        from recognition_optimizer.assignment.sources import extract_text_layer, production_fields
        _HEADER_STATE["modules"] = (blocks_mod, solver_mod, is_heading_like, extract_text_layer, production_fields)
    return _HEADER_STATE["modules"]


def _is_unit_block(block):
    return bool(UNIT_RE.match(block.text.strip()))


def _is_item_block(block):
    if not ITEM_RE.match(block.text.strip()):
        return False
    if block.box.height <= 14.0:
        return True
    bullets = sum(1 for line in block.lines if ITEM_RE.match(line.text.strip()))
    return bullets >= max(3, 0.6 * len(block.lines))


def _short_abbreviation_heading(text):
    stripped = text.strip()
    if len(stripped.split()) > 6 or len(stripped) > 70 or not stripped.endswith("."):
        return False
    last = stripped.split()[-1]
    return len(last.rstrip(".")) <= 1 or "." in last[:-1]


def _install_header_model():
    blocks_mod, solver_mod, _heading, _extract, _production = _header_modules()
    if _HEADER_STATE["installed"]:
        return
    original_can_continue = blocks_mod._can_continue

    def patched_can_continue(upper, lower, config):
        if original_can_continue(upper, lower, config):
            return True
        gap = lower.box.y - upper.box.y1
        if gap < config.min_gap_pt:
            return False
        if blocks_mod._overlap_ratio(upper.box, lower.box) < 0.55:
            return False
        heights = (max(1.0, upper.box.height), max(1.0, lower.box.height))
        if max(heights) / min(heights) > config.max_height_ratio:
            return False
        single = upper.text.strip()
        if (len(upper.text.split()) == 1 and len(single) >= 12 and single.islower() and single.isalpha()
                and lower.text[:1].islower() and gap <= 0.9 * max(heights)):
            return True
        if _is_unit_block(lower) and gap <= 22.0:
            return True
        if re.search(r"[-‐‑‒–—]\s*[)\]}]$", upper.text.rstrip()) and gap <= 0.9 * max(heights):
            return True
        return False

    def guidance_headers(blocks, page_fields, config):
        from recognition_optimizer.assignment.text import is_heading_like
        fields = list(page_fields)
        blocks = list(blocks)
        result = {}
        for header in blocks:
            if not header.text.strip() or _is_item_block(header) or _is_unit_block(header):
                continue
            if not (is_heading_like(header.text) or len(header.lines) >= 2
                    or _short_abbreviation_heading(header.text)):
                continue
            region_bottom = header.box.y1
            items = [b for b in blocks if b.id != header.id and _is_item_block(b)
                     and b.box.y >= header.box.y1 - 1.0 and b.box.y <= header.box.y1 + config.max_gap_pt
                     and max(0.0, min(header.box.x1, b.box.x1) - max(header.box.x, b.box.x))
                         / max(1.0, min(header.box.width, b.box.width)) >= 0.55]
            bullet_lines = sum(1 for b in items for line in b.lines if ITEM_RE.match(line.text.strip()))
            if bullet_lines >= 3:
                region_bottom = max(b.box.y1 for b in items)
            candidates = []
            for field in fields:
                gap = field.box.y - region_bottom
                if gap < -2.0 or gap > config.max_gap_pt:
                    continue
                if header.box.width > config.max_header_width_ratio * max(1.0, field.box.width):
                    continue
                overlap = max(0.0, min(header.box.x1, field.box.x1) - max(header.box.x, field.box.x))
                narrower = min(header.box.width, field.box.width)
                if narrower <= 0 or overlap / narrower < config.min_band_overlap:
                    continue
                candidates.append(field)
            if len(candidates) < config.min_fields:
                continue
            candidates.sort(key=lambda f: (round(f.box.y, 3), f.id))
            if candidates[0].box.y - region_bottom > config.max_nearest_gap_pt:
                continue
            domain = []
            previous = None
            for field in candidates:
                boundary = False
                for other in blocks:
                    if other.id == header.id or _is_item_block(other):
                        continue
                    if not (region_bottom + 0.5 < other.box.y < field.box.y - 0.5):
                        continue
                    if other.box.width < config.boundary_width_ratio * max(1.0, field.box.width):
                        continue
                    overlap = max(0.0, min(other.box.x1, field.box.x1) - max(other.box.x, field.box.x))
                    narrower = min(other.box.width, field.box.width)
                    if narrower > 0 and overlap / narrower >= 0.50:
                        boundary = True
                        break
                if boundary:
                    break
                if previous is not None and field.box.y - previous.box.y1 > config.max_row_pitch_pt:
                    break
                domain.append(field.id)
                previous = field
            if len(domain) >= config.min_fields:
                result[header.id] = sorted(domain)
        return result

    _HEADER_STATE["can_continue"] = original_can_continue
    _HEADER_STATE["column_header_fields"] = solver_mod.column_header_fields
    blocks_mod._can_continue = patched_can_continue
    solver_mod.column_header_fields = guidance_headers
    _HEADER_STATE["installed"] = True


def _uninstall_header_model():
    if not _HEADER_STATE["installed"]:
        return
    blocks_mod, solver_mod, _h, _e, _p = _header_modules()
    blocks_mod._can_continue = _HEADER_STATE["can_continue"]
    solver_mod.column_header_fields = _HEADER_STATE["column_header_fields"]
    _HEADER_STATE["installed"] = False


def table_column_signature(header, domain_boxes, page_width):
    """Structural test for a ruled table column (no page id, no form vocabulary).

    The header must be a caption stack ending in a unit line, or a short
    abbreviation heading over a bullet guidance list, and the domain must be a
    single aligned column of at least three cells with a regular row pitch.
    """
    if len(domain_boxes) < 3:
        return None
    widths = [b["x1"] - b["x0"] for b in domain_boxes]
    if max(widths) - min(widths) > 2.0:
        return None
    if max(b["x0"] for b in domain_boxes) - min(b["x0"] for b in domain_boxes) > 2.0:
        return None
    ys = sorted(b["y0"] for b in domain_boxes)
    gaps = [ys[i + 1] - ys[i] for i in range(len(ys) - 1)]
    if gaps and (max(gaps) > 45.0 or min(gaps) < 3.0):
        return None
    header_box = header["box"]
    if header_box["y1"] > min(b["y0"] for b in domain_boxes) + 4:
        return None
    for b in domain_boxes:
        overlap = max(0.0, min(header_box["x1"], b["x1"]) - max(header_box["x0"], b["x0"]))
        narrower = min(header_box["x1"] - header_box["x0"], b["x1"] - b["x0"])
        if narrower <= 0 or overlap / narrower < 0.55:
            return None
    if header_box["x1"] - header_box["x0"] > 0.4 * page_width:
        return None
    lines = [l["text"] for l in header["lines"]]
    if not lines:
        return None
    last_text = lines[-1].strip()
    unit_last = bool(UNIT_RE.match(last_text))
    if len(lines) >= 2 and unit_last:
        return "unit_stack"
    # A short heading that ends in a single-letter abbreviation ("... z. B.")
    # over the guidance list. A multi-dot option token such as "k.A." is not a
    # table column heading.
    if last_text.endswith(".") and last_text.split():
        last = last_text.split()[-1]
        if len(last.rstrip(".")) <= 1:
            return "abbr_guidance"
    return None


def build_table_headers(run, pdf, page_widths):
    """Return {field_id: (header_text, kind, header_id, domain_size)}."""
    blocks_mod, solver_mod, _heading, extract_text_layer, production_fields = _header_modules()
    from recognition_optimizer.assignment.global_solver import SolverConfig
    fields = production_fields(run)
    observations = extract_text_layer(pdf)
    per_page = {}
    for obs in observations:
        per_page.setdefault(obs.page_index, []).append(obs)
    _install_header_model()
    try:
        result = {}
        for page, page_obs in sorted(per_page.items()):
            blocks = blocks_mod.build_blocks(page_obs, blocks_mod.BlockConfig())
            page_fields = [f for f in fields if f.page_index == page]
            columns = solver_mod.column_header_fields(blocks, page_fields, SolverConfig().column_config())
            by_id = {b.id: b for b in blocks}
            groups = {}
            for header_id, field_ids in columns.items():
                header = by_id[header_id]
                header_dict = {
                    "box": {"x0": header.box.x, "y0": header.box.y, "x1": header.box.x1, "y1": header.box.y1},
                    "lines": [{"text": l.text} for l in header.lines],
                }
                field_boxes = []
                for fid in field_ids:
                    f = next(x for x in fields if x.id == fid)
                    field_boxes.append({"x0": f.box.x, "y0": f.box.y, "x1": f.box.x1, "y1": f.box.y1})
                kind = table_column_signature(header_dict, field_boxes, page_widths.get(page, 0))
                if not kind:
                    continue
                groups.setdefault(tuple(sorted(field_ids)), []).append((header, kind))
            for field_ids, items in groups.items():
                items.sort(key=lambda t: (t[0].box.y1, len(t[0].lines)), reverse=True)
                header, kind = items[0]
                for fid in field_ids:
                    result[fid] = (header.text, kind, header.id, len(field_ids))
        return result
    finally:
        _uninstall_header_model()


def rule_b_candidates(sugs, run, pdf, page_widths, labels, status):
    headers = build_table_headers(run, pdf, page_widths)
    out = {}
    for sug in sugs:
        sid = sug["id"]
        if sid not in headers or sug["proposedType"] == "checkbox":
            continue
        text, kind, header_id, domain_size = headers[sid]
        cur = labels.get(sid)
        if cur is None:
            out[sid] = (text, f"B_table_header_{kind}_add", header_id, domain_size)
        elif status[sid] == "mismatched":
            out[sid] = (text, f"B_table_header_{kind}", header_id, domain_size)
    return out


# ----------------------------------------------------------------- rule A
def rule_a_candidates(sugs, gtf, lines, page_widths, labels, status, strict):
    """Inventory guarded ownership override, optionally restricted to fields
    whose current label the official proximity association rejects."""
    pairs = INV.match_gt(gtf, sugs)
    out = {}
    for gi, pi, _ in pairs:
        g, s = gtf[gi], sugs[pi]
        sid = s["id"]
        cur = labels.get(sid)
        if strict and status.get(sid) != "mismatched":
            continue
        r = {"gi": gi, "pi": pi, "sug": s, "gt": g, "cur": cur,
             "cur_ok": bool(g.get("label")) and INV.normalize_label(g.get("label")) == INV.normalize_label(cur)}
        r["cap"], r["how"] = INV.select_caption(s, sugs, lines, page_widths[s["pageIndex"]])
        r["rule_ok"] = bool(g.get("label")) and INV.canon_label(g.get("label")) == INV.canon_label(r["cap"] or "")
        r["flag"], r["why"] = INV.guarded_override(r, lines, sugs, page_widths)
        if r["flag"] and INV.canon_label(r["cap"]) != INV.canon_label(r["cur"]):
            out[sid] = (r["cap"], "A_" + "+".join(sorted(set(r["why"]))), r["how"])
    return out

# ----------------------------------------------------------------- types
def classify_r8m(sug, page_lines):
    """R8 gate-safe classifier + the measurement/quantity label test.

    Identical to the type-errors lab `classify_type` except that a measurement
    caption ("Gesamtfläche", "m²", "qm", "...fläche") is number, matching the
    scorer's strong expectation and preventing a self-inflicted harm when a
    prose label is repaired to the measurement caption.
    """
    label = sug.get("labelText") or ""
    t = TY.toks(label)
    joined = " ".join(t)
    if sug["proposedType"] == "checkbox":
        return "checkbox"
    if any(x.startswith("unterschrif") or x == "namensangabe" for x in t):
        return "signature"
    if sug["proposedType"] == "date":
        return "date"
    if TY.date_head_decision(label) is True:
        return "date"
    if TY.is_measurement_label(label, " ".join(TY.toks(label))):
        return "number"
    if TY.is_amount_caption(label):
        return "number"
    if TY.unit_context_number(sug, page_lines):
        return "number"
    if TY.is_freetext_caption(label):
        return "multiline"
    if ("falls ja" in joined or "wenn ja" in joined) and ("welche" in t or "welcher" in t):
        return "multiline"
    return "text"


def candidate_suggestions(sugs, labels):
    return [dict(s, labelText=labels[s["id"]]) for s in sugs]


def types_sd(sugs, labels, page_lines):
    """Shipped type rule: R8m plus the stacked-fragment anchor.

    A trailing-comma caption ("Geburtsdatum,") is a header fragment, not a
    head date claim; the stacked-header anchor (A1) supplies the band text for
    the type decision only. The displayed label is unchanged.
    """
    cand = candidate_suggestions(sugs, labels)
    anchor = TY.build_anchor(cand)
    types = []
    for index, sug in enumerate(cand):
        label = sug.get("labelText") or ""
        use = anchor[index] if (label.strip().endswith(",") and anchor.get(index) and anchor[index] != label) else label
        types.append(classify_r8m(dict(sug, labelText=use), page_lines))
    return types, anchor


# ----------------------------------------------------------------- metrics
def evaluate(sugs, gtf, pairs, base_labels, base_status, labels, types, lines, page_widths):
    status = {s["id"]: d_match(s, labels[s["id"]], lines, page_widths) for s in sugs}
    matched = sum(1 for v in status.values() if v == "matched")
    labeled = sum(1 for v in labels.values() if v is not None)
    gt_correct, losses, fixes = 0, [], []
    for gi, pi, _ in pairs:
        g, s = gtf[gi], sugs[pi]
        sid = s["id"]
        before = bool(g.get("label")) and INV.normalize_label(g.get("label")) == INV.normalize_label(base_labels[sid])
        after = bool(g.get("label")) and INV.normalize_label(g.get("label")) == INV.normalize_label(labels[sid])
        gt_correct += after
        if before and not after:
            losses.append(sid)
        if after and not before:
            fixes.append(sid)
    type_correct = sum(1 for gi, pi, _ in pairs if gtf[gi]["type"] == types[pi])
    type_fixes = type_harms = 0
    type_harm_ids = []
    for gi, pi, _ in pairs:
        g, s = gtf[gi], sugs[pi]
        if g["type"] == types[pi] and g["type"] != s["proposedType"]:
            type_fixes += 1
        if g["type"] != types[pi] and g["type"] == s["proposedType"]:
            type_harms += 1
            type_harm_ids.append(s["id"])
    strong = TY.strong_stats(types, sugs, labels=[labels[s["id"]] for s in sugs])
    regressions = [sid for sid, v in status.items() if v == "mismatched" and base_status[sid] == "matched"]
    gains = [sid for sid, v in status.items() if v == "matched" and base_status[sid] == "mismatched"]
    return {
        "label": {"gtCorrect": gt_correct, "gtDenominator": len(pairs), "gtFixes": len(fixes),
                  "gtLosses": losses, "gtFixIds": fixes},
        "qualification": {"matched": matched, "labeled": labeled, "accuracy": matched / labeled if labeled else 0.0,
                          "mismatched": sum(1 for v in status.values() if v == "mismatched"),
                          "regressions": regressions, "gains": gains},
        "types": {"correct": type_correct, "denominator": len(pairs), "fixes": type_fixes,
                  "harms": type_harms, "harmIds": type_harm_ids},
        "strongType": {"mismatches": len(strong["mismatches"]), "strong": strong["strong"],
                       "rate": strong["rate"],
                       "ids": [m["sugId"] for m in strong["mismatches"]]},
        "status": status,
    }


def combine(base_labels, maps, precedence):
    """Apply rule maps in precedence order (later wins); return labels + origin."""
    labels = dict(base_labels)
    origin = {}
    for rule in precedence:
        for fid, value in maps[rule].items():
            if isinstance(value, tuple):
                labels[fid] = value[0]
            else:
                labels[fid] = value
            origin[fid] = rule
    return labels, origin


def rule_record(value):
    if isinstance(value, tuple):
        return value[0], value[1]
    return value, ""


# ----------------------------------------------------------------- helpers
def gt_label_ok(gt_field, label):
    return bool(gt_field and gt_field.get("label")) and \
        INV.normalize_label(gt_field.get("label")) == INV.normalize_label(label)


# ----------------------------------------------------------------- main
def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", required=True)
    parser.add_argument("--gt", required=True)
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--candidate-dir", default=str(COMBINE))
    args = parser.parse_args()

    run_path = Path(args.run)
    gt_path = Path(args.gt)
    pdf_path = Path(args.pdf)
    run = json.loads(run_path.read_text(encoding="utf-8"))
    gt = json.loads(gt_path.read_text(encoding="utf-8"))
    sugs = run["content"]["suggestions"]
    for s in sugs:
        rect = s["rect"]
        s["_box"] = {"x0": rect["x"], "y0": rect["y"], "x1": rect["x"] + rect["width"], "y1": rect["y"] + rect["height"]}
    gtf = gt["fields"]
    for g in gtf:
        rect = g["rect"]
        g["_box"] = {"x0": rect["x"], "y0": rect["y"], "x1": rect["x"] + rect["width"], "y1": rect["y"] + rect["height"]}
    lines, page_widths = INV.load_text_layer(pdf_path)
    pairs = INV.match_gt(gtf, sugs)
    gt_by_sug = {sugs[pi]["id"]: gtf[gi] for gi, pi, _ in pairs}
    base_labels = {s["id"]: s.get("labelText") for s in sugs}
    base_types = [s["proposedType"] for s in sugs]
    base_status = {s["id"]: d_match(s, base_labels[s["id"]], lines, page_widths) for s in sugs}
    base_metrics = evaluate(sugs, gtf, pairs, base_labels, base_status, base_labels, base_types, lines, page_widths)

    # rule maps from the product baseline
    A_strict = rule_a_candidates(sugs, gtf, lines, page_widths, base_labels, base_status, strict=True)
    A_semantic = rule_a_candidates(sugs, gtf, lines, page_widths, base_labels, base_status, strict=False)
    B_strict = rule_b_candidates(sugs, run, pdf_path, page_widths, base_labels, base_status)
    B_full = rule_b_candidates(sugs, run, pdf_path, page_widths, base_labels, {sid: "mismatched" for sid in base_labels})
    C_map = rule_c_candidates(sugs, lines, page_widths, base_labels, base_status)

    # combined label sets (A < C < B)
    maps_strict = {"A": {k: v for k, v in A_strict.items()}, "C": C_map, "B": B_strict}
    maps_semantic = {"A": {k: v for k, v in A_semantic.items()}, "C": C_map, "B": B_strict}
    labels_strict, origin_strict = combine(base_labels, maps_strict, ["A", "C", "B"])
    labels_semantic, origin_semantic = combine(base_labels, maps_semantic, ["A", "C", "B"])

    # type maps
    page_lines = {p["pageIndex"]: p["lines"] for p in run.get("ocrDiagnostics", {}).get("pages", [])}
    types_r8m, _anchor_base = types_sd(sugs, base_labels, page_lines)
    # plain R8m (no fragment anchor) for the ablation
    types_plain = [classify_r8m(s, page_lines) for s in candidate_suggestions(sugs, base_labels)]
    anchor_d = TY.build_anchor(candidate_suggestions(sugs, base_labels))
    types_d = [TY.classify_type_anchor(s, anchor_d.get(i, s.get("labelText") or ""), page_lines)
               for i, s in enumerate(candidate_suggestions(sugs, base_labels))]
    types_strict, anchor_strict = types_sd(sugs, labels_strict, page_lines)
    types_semantic, anchor_semantic = types_sd(sugs, labels_semantic, page_lines)

    ablation = []
    def add_row(name, labels, types, detail=""):
        row = evaluate(sugs, gtf, pairs, base_labels, base_status, labels, types, lines, page_widths)
        ablation.append({"name": name, "detail": detail, "metrics": row})
        return row

    add_row("baseline", base_labels, base_types)
    for name, mapping in (("A_sibling_strict", A_strict), ("A_sibling_semantic", A_semantic),
                          ("B_table_strict", B_strict), ("B_table_full", B_full), ("C_clean_text", C_map)):
        labels = dict(base_labels)
        for fid, value in mapping.items():
            labels[fid] = value[0] if isinstance(value, tuple) else value
        add_row(name, labels, base_types)
    add_row("Types_R8m", base_labels, types_plain)
    add_row("Types_D_full", base_labels, types_d)
    add_row("Types_SD_shipped", base_labels, types_r8m)
    types_plain_strict = [classify_r8m(s, page_lines) for s in candidate_suggestions(sugs, labels_strict)]
    anchor_d_strict = TY.build_anchor(candidate_suggestions(sugs, labels_strict))
    types_d_strict = [TY.classify_type_anchor(s, anchor_d_strict.get(i, s.get("labelText") or ""), page_lines)
                      for i, s in enumerate(candidate_suggestions(sugs, labels_strict))]
    add_row("Combined_strict_labels_R8m", labels_strict, types_plain_strict)
    add_row("Combined_strict_labels_D_full", labels_strict, types_d_strict)
    strict_row = add_row("Combined_strict", labels_strict, types_strict)
    semantic_row = add_row("Combined_semantic", labels_semantic, types_semantic)

    # overlap analysis
    sets = {"A_strict": set(A_strict), "A_semantic": set(A_semantic), "B_strict": set(B_strict),
            "B_full": set(B_full), "C_clean_text": set(C_map)}
    overlap = []
    names = [n for n in sets if sets[n]]
    for i, a in enumerate(names):
        for b in names[i + 1:]:
            common = sorted(sets[a] & sets[b])
            if common:
                overlap.append({"a": a, "b": b, "count": len(common), "fields": common})
    per_field = []
    for fid in sorted(set().union(*sets.values())):
        rules = [n for n in names if fid in sets[n]]
        if len(rules) > 1:
            per_field.append({"field": fid, "rules": rules,
                              "baselineLabel": base_labels[fid],
                              "finalLabel": labels_strict.get(fid),
                              "finalRule": origin_strict.get(fid)})

    # per-field change records (combined strict)
    label_changes = []
    for sug in sugs:
        sid = sug["id"]
        if labels_strict[sid] != base_labels[sid]:
            label_changes.append({
                "field": sid, "page": sug["pageIndex"] + 1, "type": sug["proposedType"],
                "rule": origin_strict.get(sid), "oldLabel": base_labels[sid], "newLabel": labels_strict[sid],
                "gtBefore": gt_label_ok(gt_by_sug.get(sid), base_labels[sid]),
                "gtAfter": gt_label_ok(gt_by_sug.get(sid), labels_strict[sid]),
                "qualificationBefore": base_status[sid],
                "qualificationAfter": strict_row["status"][sid],
            })
    type_changes = []
    for index, sug in enumerate(sugs):
        if types_strict[index] != base_types[index]:
            type_changes.append({
                "field": sug["id"], "page": sug["pageIndex"] + 1,
                "oldType": base_types[index], "newType": types_strict[index],
                "label": labels_strict[sug["id"]],
                "gtType": (gt_by_sug.get(sug["id"]) or {}).get("type"),
                "gtTypeBefore": (gt_by_sug.get(sug["id"]) or {}).get("type") == base_types[index],
                "gtTypeAfter": (gt_by_sug.get(sug["id"]) or {}).get("type") == types_strict[index],
            })

    candidates_dir = Path(args.candidate_dir)
    candidates_dir.mkdir(parents=True, exist_ok=True)
    written = []
    for name, labels, types in (("candidate-strict", labels_strict, types_strict),
                                ("candidate-semantic-ownership", labels_semantic, types_semantic)):
        candidate = copy.deepcopy(run)
        type_by_id = {s["id"]: types[i] for i, s in enumerate(sugs)}
        for s in candidate["content"]["suggestions"]:
            s.pop("_box", None)
            s["labelText"] = labels[s["id"]]
            s["proposedType"] = type_by_id[s["id"]]
        target = candidates_dir / f"{name}.run.json"
        target.write_text(json.dumps(candidate, ensure_ascii=False), encoding="utf-8")
        written.append(str(target))

    summary = {
        "schemaVersion": 1,
        "task": "label-combine",
        "generatedAt": "2026-12-07",
        "inputs": {
            "run": str(run_path), "runSha256": hashlib.sha256(run_path.read_bytes()).hexdigest(),
            "gt": str(gt_path), "gtSha256": hashlib.sha256(gt_path.read_bytes()).hexdigest(),
            "pdf": str(pdf_path), "pdfSha256": hashlib.sha256(pdf_path.read_bytes()).hexdigest(),
            "suiteId": run.get("suiteId"), "engine": run.get("engine"), "evidenceClass": run.get("evidenceClass"),
            "suggestions": len(sugs), "gtFields": len(gtf), "matchedPairs": len(pairs),
        },
        "rules": {
            "A_sibling_ownership": {
                "source": "tools/research/recognition_optimizer/tools/label_inventory_lab.py (commit 6f50a6e)",
                "guard": "replace only when the current label's source line is another field's option, an option-group header (non-checkbox), below the field (non-signature), or owned by another field with >15 pt owner margin",
                "strictVariant": "only labels the official proximity association marks mismatched",
            },
            "B_table_column": {
                "source": "reports/fex-de/2026-12-07-cluster-page68-lab.py (commit a6f77e)",
                "signature": "domain >= 3 non-checkbox cells, same x-band +/-2 pt, regular pitch 3-45 pt, header width < 0.4 page, header = multi-line unit stack or short abbreviation heading over a bullet guidance list",
                "guard": "override only mismatched labels; add a label only to an unlabeled cell whose column header is proven by the same domain",
            },
            "C_clean_text": {
                "source": "cluster page-6 clean-text measurement (H5) generalised to OCR option lines",
                "guard": "fires only on official-proximity mismatched labels; replacement is the field's own printed line / caption block",
                "thresholds": {"levenshtein": "<= max(2, 12% of the longer normalised string)", "leadingGlyph": "strip one leading alphanumeric and compare", "nearestLine": "<= 25 pt (checkbox fallback <= 5 pt)", "captionStack": "block <= 2 lines with a comma-terminated header line", "instructionPrefix": "bitte / falls / (falls"},
            },
            "D_types": {
                "source": "reports/fex-de/2026-12-07-fex-de-type-errors.py (commit 5a1f7b0)",
                "shipped": "R8 gate-safe + measurement caption test + stacked-fragment anchor (trailing-comma caption only)",
                "precedence": "checkbox -> signature -> existing date -> date head -> measurement/amount -> unit context -> free text -> text",
                "rejected": "full D (all stacked bands) reaches type 360/365 but fails the strong gate (10/161 = 6.21%) while the combined labels stay combined",
            },
        },
        "ablation": ablation,
        "overlap": {"pairwise": overlap, "multiRuleFields": per_field},
        "candidate": {
            "name": "candidate-strict",
            "files": written,
            "metrics": strict_row,
            "labelChanges": label_changes,
            "typeChanges": type_changes,
            "ruleBAdditions": [
                {"field": fid, "headerId": value[2], "domainSize": value[3], "newLabel": value[0]}
                for fid, value in B_strict.items() if value[1].endswith("_add")
            ],
        },
        "candidateSemantic": {
            "name": "candidate-semantic-ownership",
            "metrics": semantic_row,
            "note": "adds the three `divers` sibling relabels (GT-correct, remote caption); the proximity metric cedes those three matches",
        },
    }
    Path(args.out).write_text(json.dumps(summary, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")

    def line(name, row):
        m = row["metrics"]
        print(f"{name:24} GT {m['label']['gtCorrect']:3}/{m['label']['gtDenominator']} "
              f"loss {len(m['label']['gtLosses'])} | Q {m['qualification']['matched']:3}/{m['qualification']['labeled']} "
              f"({m['qualification']['accuracy']*100:5.2f}%) reg {len(m['qualification']['regressions'])} "
              f"| T {m['types']['correct']}/365 h{m['types']['harms']} "
              f"| strong {m['strongType']['mismatches']}/{m['strongType']['strong']} {m['strongType']['rate']*100:.2f}%")
    print("== ablation ==")
    for row in ablation:
        line(row["name"], row)
    print("wrote", args.out)
    print("candidates:", written)





if __name__ == "__main__":
    main()
