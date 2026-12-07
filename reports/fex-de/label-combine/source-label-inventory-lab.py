#!/usr/bin/env python3
"""T403 label inventory and general caption-ownership lab (evidence only).

Recomputes, independently from any prior estimate:
  * the official wohngeld qualification label metric (local text-line proximity,
    371 suggestions / 359 labeled / 316 matched / 43 mismatched / 0 no-source),
  * the official field-GT one-to-one IoU>=0.5 matching and label comparison,
  * a general geometric caption-ownership rule and a guarded override.

No product code, no form-specific vocabulary, no scorer or GT change.

Usage:
  python3 tools/research/recognition_optimizer/tools/label_inventory_lab.py \
    --run reports/t403/run-20261206-main-e2e-501/wohngeld-run.json \
    --gt  reports/t403/lab-fex-de-textmissing/field-gt-v3.json \
    --pdf reports/t403/run-20261206-main-e2e-501/Wohngeldantrag.pdf \
    --out reports/fex-de/2026-12-07-t403-label-inventory.json
"""
from __future__ import annotations

import argparse
import json
import math
import re
import subprocess
import unicodedata
from collections import Counter, defaultdict
from pathlib import Path

# ---------------------------------------------------------------- normalization
def fold(text):
    return str(text).lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")

def normalize_label(value):
    """Dart _normalizeLabel: collapse, lowercase, fold umlauts, keep L/N."""
    text = " ".join(str(value or "").split()).lower()
    for a, b in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        text = text.replace(a, b)
    out, pending = [], False
    for ch in text:
        cat = unicodedata.category(ch)
        if cat.startswith("L") or cat.startswith("N"):
            if pending and out:
                out.append(" ")
            pending = False
            out.append(ch)
        else:
            pending = True
    return "".join(out).strip()

def canon_label(value):
    """Diagnostic comparator: remove soft hyphen and line-break hyphenation."""
    text = str(value or "").replace("\xad", "").replace("-\n", "").replace("-\r\n", "")
    return normalize_label(text.replace("\n", " ").replace("\r", " "))

def norm_caption(value):
    folded = fold(value)
    out = []
    for ch in folded:
        code = ord(ch)
        if code == 0x00AD:
            continue
        if 0xE000 <= code <= 0xF8FF or code == 0x2022:
            out.append(" ")
            continue
        out.append(ch)
    return re.sub(r"\s+", " ", "".join(out)).strip()

# ------------------------------------------------------------------- geometry
def xover(a, b):
    return max(0.0, min(a["x1"], b["x1"]) - max(a["x0"], b["x0"]))

def ovarea(a, b):
    w = min(a["x1"], b["x1"]) - max(a["x0"], b["x0"])
    h = min(a["y1"], b["y1"]) - max(a["y0"], b["y0"])
    return max(0.0, w) * max(0.0, h)

def iou(a, b):
    inter = ovarea(a, b)
    union = (a["x1"] - a["x0"]) * (a["y1"] - a["y0"]) + (b["x1"] - b["x0"]) * (b["y1"] - b["y0"]) - inter
    return inter / union if union > 0 else 0.0

def label_distance(field, line):
    if line["y1"] >= field["y0"] - 4 and line["y0"] <= field["y1"] + 4 and line["x1"] >= field["x0"] - 4 and line["x0"] <= field["x1"] + 4:
        return 0.0
    if line["y1"] <= field["y0"] + 4:
        gy = max(0.0, field["y0"] - line["y1"])
        gx = field["x0"] - line["x1"] if line["x1"] < field["x0"] else (line["x0"] - field["x1"] if line["x0"] > field["x1"] else 0.0)
        return gy + gx * 0.25
    if line["x1"] <= field["x0"] + 4:
        gx = max(0.0, field["x0"] - line["x1"])
        gy = field["y0"] - line["y1"] if line["y1"] < field["y0"] else (line["y0"] - field["y1"] if line["y0"] > field["y1"] else 0.0)
        return gx + gy * 0.25
    dx = max(0.0, max(field["x0"] - line["x1"], line["x0"] - field["x1"]))
    dy = max(0.0, max(field["y0"] - line["y1"], line["y0"] - field["y1"]))
    return math.hypot(dx, dy)

def rel_of(field, line):
    if line is None:
        return "none"
    if line["x1"] > field["x0"] + 2 and line["x0"] < field["x1"] - 2 and line["y1"] > field["y0"] + 2 and line["y0"] < field["y1"] - 2:
        return "inline"
    if line["y0"] >= field["y1"] - 2:
        return "below"
    if line["y1"] <= field["y0"] + 4:
        return "above"
    if line["y1"] >= field["y0"] - 2 and line["y0"] <= field["y1"] + 2:
        return "same_row"
    return "other"

# ------------------------------------------------------------- text layer load
def load_text_layer(pdf):
    result = subprocess.run(["pdftotext", "-bbox-layout", "-enc", "UTF-8", str(pdf), "-"], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("pdftotext failed")
    xml = result.stdout
    page_re = re.compile(r'<page width="([0-9.]+)" height="([0-9.]+)">(.*?)</page>', re.S)
    line_re = re.compile(r'<line xMin="([0-9.]+)" yMin="([0-9.]+)" xMax="([0-9.]+)" yMax="([0-9.]+)">(.*?)</line>', re.S)
    word_re = re.compile(r'<word[^>]*>(.*?)</word>', re.S)
    def unesc(s):
        return s.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", '"').replace("&apos;", "'")
    lines, widths = [], {}
    for page_index, page in enumerate(page_re.finditer(xml)):
        widths[page_index] = float(page.group(1))
        for lm in line_re.finditer(page.group(3)):
            text = " ".join(unesc(w) for w in word_re.findall(lm.group(5))).strip()
            if text:
                lines.append({"page": page_index, "x0": float(lm.group(1)), "y0": float(lm.group(2)),
                              "x1": float(lm.group(3)), "y1": float(lm.group(4)), "text": text})
    return lines, widths

# --------------------------------------------- official qualification label match
VALUE_TOKENS = {"ja", "nein", "m 2", "m2", "euro", "cent", "k a", "k.a.", "k.a", "21"}
NON_OPTION = {"m 2", "m2", "euro", "cent"}

def is_nonopt(line):
    text = norm_caption(line["text"])
    return not text or text in NON_OPTION or bool(re.fullmatch(r"[0-9 .,;:()\-]+", text))

def is_value(line):
    text = norm_caption(line["text"])
    return not text or text in VALUE_TOKENS or is_nonopt(line)

def is_group(line, pw):
    return pw > 0 and (line["x1"] - line["x0"]) > 0.4 * pw

def inside(f, l):
    return l["x1"] > f["x0"] + 2 and l["x0"] < f["x1"] - 2 and l["y1"] > f["y0"] + 2 and l["y0"] < f["y1"] - 2

def same_row(f, l):
    return l["y1"] >= f["y0"] - 2 and l["y0"] <= f["y1"] + 2

def above_aligned(f, l):
    return l["y1"] <= f["y0"] + 4 and l["x1"] >= f["x0"] - 4 and l["x0"] <= f["x1"] + 4

def left_aligned(f, l):
    return l["x1"] <= f["x0"] + 4 and l["y1"] >= f["y0"] - 4 and l["y0"] <= f["y1"] + 4

def vgap(f, l):
    return max(0.0, f["y0"] - l["y1"])

def caption_block_text(block):
    ordered = sorted(block, key=lambda l: (l["y0"], l["x0"]))
    parts = []
    for line in ordered:
        text = line["text"].strip()
        if parts and parts[-1].endswith("-"):
            parts[-1] = parts[-1][:-1] + text
        else:
            parts.append(text)
    return " ".join(parts)

def build_inline_stack(anchor, inline, pw):
    stack, cur = [anchor], anchor
    while True:
        nxt = [l for l in inline if all(l is not x for x in stack) and abs(l["y0"] - cur["y1"]) <= 6
               and l["x1"] >= cur["x0"] - 4 and l["x0"] <= cur["x1"] + 4 and not is_group(l, pw) and not is_value(l)]
        if not nxt:
            break
        cur = min(nxt, key=lambda l: abs(l["y0"] - cur["y1"]))
        stack.append(cur)
    return stack

def build_stack_up(anchor, lines, pw):
    stack, cur = [anchor], anchor
    while True:
        nxt = [l for l in lines if all(l is not x for x in stack) and l["y1"] <= cur["y0"] + 4
               and 0 <= cur["y0"] - l["y1"] <= 12 and l["x1"] >= cur["x0"] - 4 and l["x0"] <= cur["x1"] + 4
               and not is_group(l, pw) and not is_value(l)]
        if not nxt:
            break
        cur = min(nxt, key=lambda l: cur["y0"] - l["y1"])
        stack.append(cur)
    return stack

def build_left_stack(anchor, left, pw):
    stack, cur = [anchor], anchor
    while True:
        nxt = [l for l in left if all(l is not x for x in stack) and l["y1"] <= cur["y0"] + 4
               and 0 <= cur["y0"] - l["y1"] <= 8 and l["x1"] >= cur["x0"] - 4 and l["x0"] <= cur["x1"] + 4
               and not is_group(l, pw) and not is_value(l)]
        if not nxt:
            break
        cur = min(nxt, key=lambda l: cur["y0"] - l["y1"])
        stack.append(cur)
    return stack

def caption_block(sug, lines, pw):
    f, page = sug["_box"], sug["pageIndex"]
    page_lines = [l for l in lines if l["page"] == page]
    if sug["proposedType"] == "checkbox":
        row = [l for l in page_lines if same_row(f, l)]
        right = [l for l in row if l["x0"] >= f["x1"] - 2 and not is_group(l, pw) and not is_nonopt(l)]
        if right:
            return [min(right, key=lambda l: l["x0"] - f["x1"])]
        left = [l for l in row if l["x1"] <= f["x0"] + 2 and not is_group(l, pw) and not is_nonopt(l)]
        if left:
            return [max(left, key=lambda l: l["x1"])]
        return None
    inline = [l for l in page_lines if inside(f, l) and not is_value(l) and not is_group(l, pw)]
    if inline:
        anchor = max(inline, key=lambda l: ovarea(f, l))
        return build_inline_stack(anchor, inline, pw)
    above = [l for l in page_lines if above_aligned(f, l) and not is_group(l, pw) and not is_value(l)]
    if above:
        anchor = min(above, key=lambda l: vgap(f, l))
        if vgap(f, anchor) <= 140:
            return build_stack_up(anchor, page_lines, pw)
    left = [l for l in page_lines if left_aligned(f, l) and not is_value(l) and not is_group(l, pw)]
    if left:
        return build_left_stack(max(left, key=lambda l: l["x1"]), left, pw)
    return None

def nearest_match(sug, lines):
    f, page, label = sug["_box"], sug["pageIndex"], sug.get("labelText")
    if label is None:
        return "notLabeled", None
    folded = fold(label).strip()
    if not folded:
        return "notLabeled", None
    nearest, nd = None, float("inf")
    for line in lines:
        if line["page"] != page:
            continue
        d = label_distance(f, line)
        if d < nd:
            nearest, nd = line, d
    if nearest is None or nd > 140:
        return "noSource", nearest
    source = fold(nearest["text"]).strip()
    if source == folded or (len(source) >= 3 and source in folded) or (len(folded) >= 3 and folded in source):
        return "matched", nearest
    joined = " ".join(l["text"] for l in lines if l["page"] == page and abs(l["y0"] - nearest["y1"]) < 6
                      and l["x0"] <= nearest["x1"] + 4 and l["x1"] >= nearest["x0"] - 4)
    joined = fold(joined).strip()
    if joined == folded or (len(joined) >= 3 and joined in folded) or (len(folded) >= 3 and folded in joined):
        return "matched", nearest
    return "mismatched", nearest

def qualification_match(sug, lines, pw):
    label = sug.get("labelText")
    if label is None:
        return "notLabeled", None
    status, nearest = nearest_match(sug, lines)
    if status == "matched":
        return status, nearest
    block = caption_block(sug, lines, pw)
    if block:
        caption = norm_caption(caption_block_text(block))
        folded = norm_caption(label)
        if caption and folded and caption == folded:
            return "matched", nearest
    return status, nearest

# ------------------------------------------------------- field-GT one-to-one match
def match_gt(gt_fields, predictions):
    candidates = []
    for gi, g in enumerate(gt_fields):
        gb = g["_box"]
        for pi, p in enumerate(predictions):
            if p["pageIndex"] != g["pageIndex"]:
                continue
            score = iou(gb, p["_box"])
            if score >= 0.5:
                candidates.append((-score, g["pageIndex"], gi, pi))
    candidates.sort()
    used_g, used_p, pairs = set(), set(), []
    for neg, _page, gi, pi in candidates:
        if gi in used_g or pi in used_p:
            continue
        used_g.add(gi); used_p.add(pi)
        pairs.append((gi, pi, -neg))
    return pairs

# -------------------------------------------------------- ownership rule (lab)
def line_like(l):
    return bool(norm_caption(l["text"])) and not is_value(l)

def is_parenthetical(l):
    text = l["text"].strip()
    return text.startswith("(") and text.endswith(")") and len(text) < 80

def option_owner(line, predictions):
    """The checkbox whose nearest right caption is this line, if any."""
    page = line["page"]
    for box in predictions:
        if box["proposedType"] != "checkbox" or box["pageIndex"] != page:
            continue
        f = box["_box"]
        if not (f["y1"] >= line["y0"] - 2 and f["y0"] <= line["y1"] + 2 and -2 <= line["x0"] - f["x1"] <= 60):
            continue
        rights = [l for l in line["_all"] if l["page"] == page and l["y1"] >= f["y0"] - 2 and l["y0"] <= f["y1"] + 2
                  and l["x0"] >= f["x1"] - 2 and not is_value(l) and not (len(l["text"].strip()) > 80)]
        if rights and min(rights, key=lambda l: l["x0"] - f["x1"]) is line:
            return box
    return None

def is_option_group_header(line, predictions):
    below = [b for b in predictions if b["proposedType"] == "checkbox" and b["pageIndex"] == line["page"]
             and b["_box"]["y0"] >= line["y1"] - 2 and b["_box"]["y0"] - line["y1"] <= 35
             and line["x0"] - 12 <= b["_box"]["x0"] <= line["x1"] + 12]
    return len(below) >= 2

def select_caption(field, predictions, lines, pw):
    f, page = field["_box"], field["pageIndex"]
    page_lines = [l for l in lines if l["page"] == page]
    for l in page_lines:
        l["_all"] = lines

    if field["proposedType"] == "checkbox":
        row = [l for l in page_lines if same_row(f, l)]
        rights = []
        for l in row:
            gap = l["x0"] - f["x1"]
            if gap < -2 or gap > 60 or is_group(l, pw) or len(l["text"].strip()) > 80 or is_nonopt(l):
                continue
            owner = option_owner(l, predictions)
            if owner is not None and owner["id"] != field["id"]:
                continue
            rights.append((max(0.0, gap), l))
        if rights:
            anchor = min(rights, key=lambda t: (t[0], t[1]["y0"]))[1]
            parts = [anchor["text"].strip()]
            if parts[-1].endswith("-"):
                below = [l for l in page_lines if 0 <= l["y0"] - anchor["y1"] <= 12 and xover(l, anchor) > 0 and line_like(l)]
                if below:
                    parts = [parts[0][:-1] + min(below, key=lambda l: l["y0"] - anchor["y1"])["text"].strip()]
            return " ".join(parts).strip(), "right"
        lefts = [l for l in row if -2 <= f["x0"] - l["x1"] <= 40 and not is_group(l, pw) and not is_nonopt(l)]
        if lefts:
            return min(lefts, key=lambda l: f["x0"] - l["x1"])["text"].strip(), "left"
        return None, "none"

    def eligible(l):
        return line_like(l) and not is_group(l, pw) and not is_option_group_header(l, predictions) and not is_parenthetical(l)

    def same_stack(a, b):
        ov = xover(a, b)
        return ov > 0 and ov / max(1e-6, min(a["x1"] - a["x0"], b["x1"] - b["x0"])) >= 0.6

    def stack_block(anchor):
        stack, cur = [anchor], anchor
        while True:
            nxt = [l for l in page_lines if all(l is not x for x in stack) and l["y1"] <= cur["y0"] + 4
                   and 0 <= cur["y0"] - l["y1"] <= 12 and same_stack(l, cur) and eligible(l)]
            if not nxt:
                break
            cur = min(nxt, key=lambda l: cur["y0"] - l["y1"])
            stack.append(cur)
        cur = anchor
        while True:
            nxt = [l for l in page_lines if all(l is not x for x in stack) and l["y0"] >= cur["y1"] - 4
                   and 0 <= l["y0"] - cur["y1"] <= 12 and same_stack(l, cur) and eligible(l)]
            if not nxt:
                break
            cur = min(nxt, key=lambda l: l["y0"] - cur["y1"])
            stack.append(cur)
        return stack

    width = f["x1"] - f["x0"]
    above = []
    for l in page_lines:
        if l["y1"] > f["y0"] + 4:
            continue
        gap = f["y0"] - l["y1"]
        if gap > 140:
            continue
        ov = xover(f, l)
        if ov <= 0:
            continue
        projection = ov / max(1e-6, min(width, l["x1"] - l["x0"]))
        if projection >= 0.45 and eligible(l):
            above.append((gap, projection, l))
    if above:
        above.sort(key=lambda t: (t[0], -t[1], -(t[2]["x1"] - t[2]["x0"])))
        g0 = above[0][0]
        near = [t for t in above if t[0] <= g0 + 0.6]
        anchor = max(near, key=lambda t: (t[1], t[2]["x1"] - t[2]["x0"]))[2]
        return caption_block_text(stack_block(anchor)), "above"

    col = [l for l in page_lines if l["y1"] <= f["y0"] + 4 and xover(f, l) > 0
           and xover(f, l) / max(1e-6, min(width, l["x1"] - l["x0"])) >= 0.6 and eligible(l)]
    if col:
        return max(col, key=lambda l: l["x1"] - l["x0"])["text"].strip(), "column"

    inline = [l for l in page_lines if inside(f, l) and line_like(l) and not is_group(l, pw)]
    if inline:
        return caption_block_text(build_inline_stack(max(inline, key=lambda l: ovarea(f, l)), inline, pw)), "inline"

    left = [l for l in page_lines if l["x1"] <= f["x0"] + 4 and f["x1"] >= l["x0"] - 4
            and l["y1"] >= f["y0"] - 2 and l["y0"] <= f["y1"] + 2 and f["x0"] - l["x1"] <= 15 and eligible(l)]
    if left:
        return caption_block_text(build_left_stack(max(left, key=lambda l: l["x1"]), left, pw)), "left"
    return None, "none"

def current_line(r, lines):
    f, page, cur = r["sug"]["_box"], r["sug"]["pageIndex"], r["cur"]
    if not cur:
        return None
    best, bd = None, float("inf")
    for l in lines:
        if l["page"] != page:
            continue
        cl, cc = canon_label(l["text"]), canon_label(cur)
        if not cl or not cc:
            continue
        A, B = set(cl.split()), set(cc.split())
        jac = len(A & B) / len(A | B) if A and B else 0.0
        if cl == cc or cl in cc or cc in cl or jac >= 0.6:
            d = label_distance(f, l)
            if d < bd:
                best, bd = l, d
    return best

def owner_field(line, r, predictions):
    f = r["sug"]["_box"]
    best, bd = None, float("inf")
    for box in predictions:
        if box["pageIndex"] != r["sug"]["pageIndex"] or box["id"] == r["sug"]["id"]:
            continue
        d = label_distance(box["_box"], line)
        if d < bd:
            best, bd = box, d
    return best, bd, label_distance(f, line)

def cap_quality(cap):
    if not cap:
        return False
    text = cap.strip()
    if len(text) < 2 or text.endswith("-"):
        return False
    if text.startswith("(") and text.endswith(")"):
        return False
    return not all(ch in " -.,;:()/" for ch in text)

def guarded_override(r, lines, predictions, pws):
    """Reassign only when the current label's source line is another field's."""
    cap, how = select_caption(r["sug"], predictions, lines, pws[r["sug"]["pageIndex"]])
    r["cap"], r["how"] = cap, how
    if not cap_quality(cap):
        return False, []
    line = current_line(r, lines)
    if line is None:
        return False, []
    cc, pc = canon_label(r["cur"]), canon_label(cap)
    if cc and pc and (cc in pc or pc in cc):
        return False, ["similar"]
    f = r["sug"]["_box"]
    fd = label_distance(f, line)
    reasons = []
    owner = option_owner(line, predictions)
    if owner is not None and owner["id"] != r["sug"]["id"]:
        reasons.append("borrowed_option")
    if r["sug"]["proposedType"] != "checkbox" and is_option_group_header(line, predictions) and fd > 6:
        reasons.append("group_header")
    if rel_of(f, line) == "below" and r["sug"]["proposedType"] != "signature":
        reasons.append("from_below")
    other, bd, _ = owner_field(line, r, predictions)
    if other is not None and bd <= 6 and fd > bd + 15:
        reasons.append("owned_by_other_field")
    return bool(reasons), reasons

# ------------------------------------------------------------------------ main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--gt", required=True)
    ap.add_argument("--pdf", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    run = json.loads(Path(args.run).read_text())
    gt = json.loads(Path(args.gt).read_text())
    predictions = []
    for s in run["content"]["suggestions"]:
        rect = s["rect"]
        s["_box"] = {"x0": rect["x"], "y0": rect["y"], "x1": rect["x"] + rect["width"], "y1": rect["y"] + rect["height"]}
        predictions.append(s)
    gt_fields = []
    for g in gt["fields"]:
        rect = g["rect"]
        g["_box"] = {"x0": rect["x"], "y0": rect["y"], "x1": rect["x"] + rect["width"], "y1": rect["y"] + rect["height"]}
        gt_fields.append(g)

    lines, pws = load_text_layer(args.pdf)

    # official qualification metric
    q = Counter()
    qids = {"mismatched": [], "notLabeled": []}
    for sug in predictions:
        status, _ = qualification_match(sug, lines, pws[sug["pageIndex"]])
        q[status] += 1
        if status in qids:
            qids[status].append(sug["id"])
    labeled = sum(1 for s in predictions if s.get("labelText") is not None)
    print("qualification:", dict(q), "labeled", labeled, "accuracy", round(q["matched"] / labeled, 6))

    # field-GT metric
    pairs = match_gt(gt_fields, predictions)
    results = []
    for gi, pi, _ in pairs:
        g, s = gt_fields[gi], predictions[pi]
        cur = s.get("labelText")
        cur_ok = bool(g.get("label")) and normalize_label(g.get("label")) == normalize_label(cur)
        results.append({"gi": gi, "pi": pi, "sug": s, "gt": g, "cur": cur, "cur_ok": cur_ok})
    cur_ok = sum(r["cur_ok"] for r in results)
    print("field-GT: matched", len(pairs), "label correct", cur_ok, "/", len(pairs))

    # ownership rule
    for r in results:
        r["cap"], r["how"] = select_caption(r["sug"], predictions, lines, pws[r["sug"]["pageIndex"]])
        r["rule_ok"] = bool(r["gt"].get("label")) and canon_label(r["gt"].get("label")) == canon_label(r["cap"] or "")
        r["flag"], r["why"] = guarded_override(r, lines, predictions, pws)
    guard_changed = [r for r in results if r["flag"] and canon_label(r["cap"]) != canon_label(r["cur"])]
    fixes = [r for r in guard_changed if r["rule_ok"] and not r["cur_ok"]]
    losses = [r for r in guard_changed if r["cur_ok"] and not r["rule_ok"]]
    correct_after = sum((r["rule_ok"] if (r["flag"] and canon_label(r["cap"]) != canon_label(r["cur"])) else r["cur_ok"]) for r in results)
    print("guarded: changed", len(guard_changed), "fixes", len(fixes), "losses", len(losses), "correct", correct_after, "/", len(results))
    print("fix ids", [r["sug"]["id"] for r in fixes])
    print("loss ids", [r["sug"]["id"] for r in losses])

    summary = {
        "qualification": {"suggestions": len(predictions), "labeled": labeled, "matched": q["matched"],
                          "mismatched": q["mismatched"], "noSource": q["noSource"],
                          "mismatchedIds": qids["mismatched"], "notLabeledIds": qids["notLabeled"]},
        "fieldGt": {"matchedPairs": len(pairs), "labelCorrect": cur_ok, "labelWrong": len(pairs) - cur_ok},
        "guardedRule": {"changed": [r["sug"]["id"] for r in guard_changed],
                        "fixes": [r["sug"]["id"] for r in fixes], "losses": [r["sug"]["id"] for r in losses],
                        "correctBefore": cur_ok, "correctAfter": correct_after},
    }
    out = Path(args.out)
    if out.exists():
        keep = json.loads(out.read_text())
    else:
        keep = {}
    keep["labRecompute"] = summary
    out.write_text(json.dumps(keep, ensure_ascii=False, indent=1))
    print("wrote", out)

if __name__ == "__main__":
    main()
