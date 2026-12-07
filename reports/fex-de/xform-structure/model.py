"""Column-family / block-anchor label ownership prototype (evidence only).

Inputs are the exact production signals a port would see: OCR line text,
rectangles and confidence (plus optional word boxes), and frozen field
rectangles. No GT, no PDF text layer and no form id/page id/vocabulary is used.

The model builds caption blocks, scores every (field, block) pair from a
general relation model (above/left/right/below, column band, row band, reach,
barrier, text role), and resolves one block per field with a capacity rule for
shared headers. It can re-label all fields or act as a conservative guard that
keeps the current label unless that label is geometrically implausible.
"""
from __future__ import annotations

import math
from statistics import median

TOL = 2.0


def _median(values, default=0.0):
    values = [v for v in values if v > 0]
    return median(values) if values else default


def rect(obj):
    if isinstance(obj, (tuple, list)):
        return tuple(float(v) for v in obj)
    return (float(obj["x"]), float(obj["y"]),
            float(obj["width"]), float(obj["height"]))


def x1(r): return r[0] + r[2]
def y1(r): return r[1] + r[3]
def cx(r): return r[0] + r[2] / 2.0
def cy(r): return r[1] + r[3] / 2.0
def area(r): return max(0.0, r[2]) * max(0.0, r[3])


def overlap_x(a, b):
    return max(0.0, min(x1(a), x1(b)) - max(a[0], b[0]))


def overlap_y(a, b):
    return max(0.0, min(y1(a), y1(b)) - max(a[1], b[1]))


def inter_area(a, b):
    return overlap_x(a, b) * overlap_y(a, b)


def union(a, b):
    left = min(a[0], b[0]); top = min(a[1], b[1])
    right = max(x1(a), x1(b)); bottom = max(y1(a), y1(b))
    return (left, top, right - left, bottom - top)


def contains_point(r, px, py, tolerance=0.0):
    return (r[0] - tolerance <= px <= x1(r) + tolerance
            and r[1] - tolerance <= py <= y1(r) + tolerance)


def norm_text(value):
    return " ".join((value or "").replace("\u00ad", "").split()).lower()


def build_blocks(labels, line_height):
    """Group OCR lines into deterministic caption blocks."""
    observations = []
    for index, label in enumerate(labels):
        text = (label.get("text") or label.get("rawText") or "").strip()
        if not text or float(label.get("confidence") or 0.0) < 0.5:
            continue
        box = rect(label["rect"])
        if box[2] <= 0 or box[3] <= 0:
            continue
        observations.append({"index": index, "text": text, "rect": box,
                             "confidence": float(label.get("confidence") or 0.0)})
    observations.sort(key=lambda o: (round(o["rect"][1], 3), round(o["rect"][0], 3)))
    blocks = []
    max_gap = max(2.0, 0.55 * line_height)
    for observation in observations:
        best = None
        best_gap = None
        for block in blocks:
            last = block["rect"]
            gap = observation["rect"][1] - y1(last)
            if gap < -1.5 or gap > max_gap:
                continue
            hov = overlap_x(last, observation["rect"]) / max(
                1e-6, min(last[2], observation["rect"][2]))
            if hov < 0.45:
                continue
            height_ratio = max(last[3], observation["rect"][3]) / max(
                1e-6, min(last[3], observation["rect"][3]))
            if height_ratio > 1.9:
                continue
            if best_gap is None or gap < best_gap:
                best, best_gap = block, gap
        if best is None:
            blocks.append({"lines": [observation], "rect": observation["rect"],
                           "texts": [observation["text"]],
                           "confidence": [observation["confidence"]]})
        else:
            best["lines"].append(observation)
            best["rect"] = union(best["rect"], observation["rect"])
            best["texts"].append(observation["text"])
            best["confidence"].append(observation["confidence"])
    result = []
    for block in blocks:
        text = " ".join(block["texts"])
        result.append({
            "text": text,
            "norm": norm_text(text),
            "rect": block["rect"],
            "line_rects": [line["rect"] for line in block["lines"]],
            "median_height": _median([line["rect"][3] for line in block["lines"]],
                                     line_height),
            "confidence": sum(block["confidence"]) / len(block["confidence"]),
            "tokens": norm_text(text).split(),
        })
    return result


def is_header(block, field_widths, page_width):
    if not block["tokens"]:
        return False
    width = block["rect"][2]
    median_width = _median(field_widths)
    return width >= max(1.5 * median_width, 0.22 * page_width) and len(block["tokens"]) >= 2


def relation(field_box, block_box, line_height):
    """Return (relation, gap, projection_overlap) or None."""
    if inter_area(field_box, block_box) > 0.35 * max(1e-6, area(block_box)):
        return None
    if contains_point(field_box, cx(block_box), cy(block_box), 0.5):
        return None
    hov = overlap_x(field_box, block_box) / max(1e-6, min(field_box[2], block_box[2]))
    vov = overlap_y(field_box, block_box) / max(1e-6, min(field_box[3], block_box[3]))
    gap_above = field_box[1] - y1(block_box)
    gap_below = block_box[1] - y1(field_box)
    gap_left = field_box[0] - x1(block_box)
    gap_right = block_box[0] - x1(field_box)
    options = []
    if vov >= 0.5 and gap_left >= -TOL:
        options.append(("left", gap_left, vov, 15.0 * line_height))
    if hov >= 0.5 and gap_above >= -TOL:
        options.append(("above", gap_above, hov, 6.0 * line_height))
    if vov >= 0.5 and gap_right >= -TOL:
        options.append(("right", gap_right, vov, 4.0 * line_height))
    if hov >= 0.5 and gap_below >= -TOL:
        options.append(("below", gap_below, hov, 2.0 * line_height))
    if not options:
        return None
    options.sort(key=lambda item: (item[1] / max(1e-6, item[3]), -item[2]))
    relation_name, gap, projection, reach = options[0]
    if gap > reach:
        return None
    return relation_name, gap, projection, reach


def barrier_between(field, block, other_fields):
    """True when another field's top edge separates block and field."""
    if field["rect"][1] <= y1(block["rect"]):
        return False
    for other in other_fields:
        if other is field:
            continue
        box = other["rect"]
        if y1(block["rect"]) - 1.0 <= box[1] <= field["rect"][1] + 1.0:
            if overlap_x(box, field["rect"]) > 0.3 * min(box[2], field["rect"][2]):
                return True
    return False


def role_penalty(field, block, line_height):
    tokens = block["tokens"]
    text = block["text"].strip()
    penalty = 0.0
    if len(tokens) >= 8:
        penalty += 0.18
    low = text.lower()
    if low.startswith("bitte") or " sie " in f" {low} ":
        penalty += 0.08
    if len(tokens) == 1 and field["type"] != "checkbox":
        penalty += 0.10
    height = block["median_height"]
    if height > 1.9 * line_height:
        penalty += 0.10
    if height < 0.55 * line_height:
        penalty += 0.08
    if text.endswith(('.', ':', ';')) and len(tokens) >= 5:
        penalty += 0.06
    return min(penalty, 0.35)


def pair_score(field, block, fields, line_height, page_width):
    rel = relation(field["rect"], block["rect"], line_height)
    if rel is None:
        return None
    relation_name, gap, projection, reach = rel
    base = {"left": 0.60, "above": 0.58, "right": 0.52, "below": 0.40}[relation_name]
    score = base
    score += 0.18 * projection
    score += 0.12 * max(0.0, 1.0 - gap / reach)
    score += 0.05 * block["confidence"]
    box, fbox = block["rect"], field["rect"]
    if abs(box[0] - fbox[0]) <= TOL or abs(x1(box) - x1(fbox)) <= TOL:
        score += 0.04
    # Column/row membership: the block must project onto the field's band.
    if relation_name == "above":
        if not (box[0] - 0.5 * line_height <= cx(fbox) <= x1(box) + 0.5 * line_height):
            score -= 0.20
    if relation_name == "left":
        if not (box[1] - 0.5 * line_height <= cy(fbox) <= y1(box) + 0.5 * line_height):
            score -= 0.20
    if relation_name == "right" and field["type"] != "checkbox":
        score -= 0.08
    if barrier_between(field, block, fields):
        score -= 0.15
    score -= role_penalty(field, block, line_height)
    return max(0.0, min(1.0, score)), relation_name, gap


def candidate_pairs(fields, blocks, line_height, page_width):
    pairs = []
    for fi, field in enumerate(fields):
        for bi, block in enumerate(blocks):
            scored = pair_score(field, block, fields, line_height, page_width)
            if scored is None:
                continue
            score, relation_name, gap = scored
            if score <= 0.0:
                continue
            pairs.append({"field": fi, "block": bi, "score": score,
                          "relation": relation_name, "gap": gap,
                          "header": is_header(block, [f["rect"][2] for f in fields],
                                              page_width)})
    return pairs


def resolve(fields, blocks, pairs, line_height):
    """Greedy capacity assignment; shared headers may label several fields."""
    pairs.sort(key=lambda p: (-p["score"], p["field"], p["block"]))
    assigned = [None] * len(fields)
    usage = {}
    for pair in pairs:
        fi, bi = pair["field"], pair["block"]
        if assigned[fi] is not None:
            continue
        block = blocks[bi]
        capacity = 1
        if pair["header"]:
            capacity = max(1, sum(
                1 for field in fields
                if block["rect"][0] - line_height <= cx(field["rect"]) <= x1(block["rect"]) + line_height
                and field["rect"][1] >= y1(block["rect"]) - line_height))
            capacity = min(capacity, 20)
        if usage.get(bi, 0) >= capacity:
            continue
        assigned[fi] = pair
        usage[bi] = usage.get(bi, 0) + 1
    return assigned


def is_square(field):
    """A small near-square box is a checkbox, independent of the proposed type."""
    _, _, width, height = field["rect"]
    short = min(width, height); long = max(width, height)
    return short >= 4 and long <= 20 and long / max(1e-6, short) <= 1.35


def option_label(field, fields, labels, line_height):
    """The option word between a checkbox and the next checkbox on its row.

    ML Kit often returns one line for a whole option row. The field's own
    option zone starts at the square's right edge and ends at the next printed
    square on the same row; only word centres in that zone belong to this
    option. This is a general row/column rule, not a vocabulary.
    """
    if not is_square(field):
        return None
    box = field["rect"]
    right_limit = None
    for other in fields:
        if other is field or not is_square(other):
            continue
        obox = other["rect"]
        if overlap_y(box, obox) < 0.5 * min(box[3], obox[3]):
            continue
        if obox[0] <= x1(box) + 1.0:
            continue
        if right_limit is None or obox[0] < right_limit:
            right_limit = obox[0]
    if right_limit is None:
        right_limit = x1(box) + 2.5 * line_height
    words = []
    for label in labels:
        line = rect(label["rect"])
        if overlap_y(box, line) < 0.4 * min(box[3], line[3]):
            continue
        for word in label.get("words") or []:
            wbox = rect(word["rect"])
            centre = cx(wbox)
            if x1(box) - 1.0 <= centre <= right_limit - 0.5:
                text = (word.get("text") or "").strip()
                if text:
                    words.append((wbox[0], text))
    if not words or len(words) > 6:
        return None
    words.sort()
    return " ".join(text for _, text in words)


def block_score_for_text(field, text, blocks, fields, line_height, page_width):
    target = norm_text(text)
    if not target:
        return 0.0
    best = 0.0
    for block in blocks:
        if not block["norm"]:
            continue
        if (block["norm"] == target or target in block["norm"]
                or block["norm"] in target):
            scored = pair_score(field, block, fields, line_height, page_width)
            if scored is not None:
                best = max(best, scored[0])
    return best


def relabel(fields, page, mode="guard", switch_min=0.60, margin=0.08):
    """Return new labels for one page.

    fields: [{id, pageIndex, rect, type, label}]
    page: {'labels': [...], 'pageWidthPt': ..., 'pageHeightPt': ...}
    mode: 'guard' (keep current unless implausible) or 'all'.
    """
    labels = page.get("labels") or []
    if not labels:
        return {field["id"]: field.get("label") for field in fields}
    line_height = _median([rect(label["rect"])[3] for label in labels], 8.0)
    blocks = build_blocks(labels, line_height)
    page_width = float(page.get("pageWidthPt") or 595.0)
    pairs = candidate_pairs(fields, blocks, line_height, page_width)
    assigned = resolve(fields, blocks, pairs, line_height)
    # Checkbox option zones are a separate, high-precision ownership signal:
    # the option word is printed between this square and the next square on the
    # same row. It outranks the general caption candidates for a small square.
    options = {field["id"]: option_label(field, fields, labels, line_height)
               for field in fields}
    option_norm = {field_id: norm_text(text)
                   for field_id, text in options.items() if text}
    out = {}
    for index, field in enumerate(fields):
        option = options.get(field["id"])
        if option and is_square(field):
            current = field.get("label")
            if current is None:
                out[field["id"]] = option
                continue
            if mode == "fill":
                out[field["id"]] = current
                continue
            if norm_text(option) == norm_text(current):
                out[field["id"]] = current
                continue
            # The current label is another option's word (same row) or prose.
            current_is_other_option = norm_text(current) in {
                text for other_id, text in option_norm.items() if other_id != field["id"]}
            if mode == "all" or current_is_other_option or len(norm_text(current).split()) > 6:
                out[field["id"]] = option
                continue
        current = field.get("label")
        best = assigned[index]
        if best is None:
            out[field["id"]] = current if mode in ("guard", "fill") else None
            continue
        if mode == "fill" and current is not None:
            out[field["id"]] = current
            continue
        block = blocks[best["block"]]
        if mode == "all":
            out[field["id"]] = block["text"] if best["score"] >= 0.55 else None
            continue
        if current is None:
            out[field["id"]] = block["text"] if best["score"] >= switch_min else None
            continue
        current_score = block_score_for_text(
            field, current, blocks, fields, line_height, page_width)
        if (best["score"] >= switch_min
                and (current_score < 0.45 or best["score"] - current_score >= margin)
                and norm_text(block["text"]) != norm_text(current)):
            out[field["id"]] = block["text"]
        else:
            out[field["id"]] = current
    return out
