
"""Cluster-page68 hypothesis measurements on the existing lab relationship model.

Runs the recognition_optimizer global label assignment (blocks + pair-cost model +
capacitated SciPy assignment) with a baseline and six cumulative general hypotheses,
then scores every variant against the v3 reference using the official one-to-one
IoU>=0.5 pairing of production suggestions to reference fields.

Evidence only: no product code, no scorer, GT or threshold change.
"""
import json, re, sys
from pathlib import Path

sys.path.insert(0, "tools/research/recognition_optimizer")

from recognition_optimizer.assignment import blocks as B
from recognition_optimizer.assignment import global_solver as GS
from recognition_optimizer.assignment.cost import column_header_fields as ORIG_HEADERS, CostWeights
from recognition_optimizer.assignment.global_solver import SolverConfig, solve_document
from recognition_optimizer.assignment.sources import extract_text_layer, production_fields
from recognition_optimizer.assignment.text import canonical_text, is_heading_like, word_count
from recognition_optimizer.benchmark.metrics import match_pairs
from recognition_optimizer.benchmark.runs import load_field_ground_truth, load_prediction_run
from recognition_optimizer.normalization import normalized_equal, whitespace

RUN = Path(sys.argv[1]); GT = Path(sys.argv[2]); PDF = Path(sys.argv[3]); OUT = Path(sys.argv[4])
WEIGHTS = CostWeights()
CONFIG = SolverConfig()

gt = load_field_ground_truth(str(GT))
run = load_prediction_run(str(RUN))
fields = gt.gt_fields
preds = run.predictions
pairs = match_pairs(fields, preds)
observations = extract_text_layer(PDF)

UNIT_RE = re.compile(r"^[-–—]?\s*(?:in\s+)?(euro|eur|€|m\s*2|m²)\s*-?$", re.I)
ITEM_RE = re.compile(r"^[-–—•]\s*")

def norm(text):
    return canonical_text(text)

def is_unit(block):
    return bool(UNIT_RE.match(block.text.strip()))

def is_item(block):
    """A bullet guidance list (single example line or a stacked example block)."""
    if not ITEM_RE.match(block.text.strip()):
        return False
    if block.box.height <= 14.0:
        return True
    bullets = sum(1 for line in block.lines if ITEM_RE.match(line.text.strip()))
    return bullets >= max(3, 0.6 * len(block.lines))

# ---------------------------------------------------------------- block patch
_orig_can_continue = B._can_continue

def patched_can_continue(upper, lower, config):
    if _orig_can_continue(upper, lower, config):
        return True
    gap = lower.box.y - upper.box.y1
    if gap < config.min_gap_pt:
        return False
    if B._overlap_ratio(upper.box, lower.box) < 0.55:
        return False
    heights = (max(1.0, upper.box.height), max(1.0, lower.box.height))
    if max(heights) / min(heights) > config.max_height_ratio:
        return False
    # (a) a long single-word line followed by a lowercase line completes a
    #     wrapped compound ("betreuungskosten" / "ggf. bitte ...").
    single = upper.text.strip()
    if (len(upper.text.split()) == 1 and len(single) >= 12
            and single.islower() and single.isalpha()
            and lower.text[:1].islower() and gap <= 0.9 * max(heights)):
        return True
    # (b) a unit line ("- in Euro -") belongs to the caption above it even
    #     when the row spacing is slightly larger than a text line gap.
    if is_unit(lower) and gap <= 22.0:
        return True
    # (c) a hyphen immediately before closing punctuation completes on the next
    #     line ("(Brutto-)" / "Einnahmen ..."), the same rule the product uses.
    if re.search(r"[-\u2010\u2011\u2012\u2013\u2014]\s*[)\]}]$", upper.text.rstrip()):
        if gap <= 0.9 * max(heights):
            return True
    return False

def install_block_patch():
    B._can_continue = patched_can_continue

def uninstall_block_patch():
    B._can_continue = _orig_can_continue

# ------------------------------------------------------- column header patch
def _short_abbreviation_heading(text):
    """A short caption that ends in an abbreviation period ("... z. B.")."""
    stripped = text.strip()
    if word_count(stripped) > 6 or len(stripped) > 70 or not stripped.endswith("."):
        return False
    last = stripped.split()[-1]
    return len(last.rstrip(".")) <= 1 or "." in last[:-1]


def guidance_headers(blocks, page_fields, config, guidance=True, unit=True):
    """Column headers with a guidance-list header region and unit exclusion."""
    fields = list(page_fields)
    blocks = list(blocks)
    result = {}
    if not guidance:
        result = dict(ORIG_HEADERS(blocks, fields, config))
    for header in blocks:
        if not header.text.strip():
            continue
        if is_item(header) or (unit and is_unit(header)):
            continue
        if not (is_heading_like(header.text) or len(header.lines) >= 2
                or _short_abbreviation_heading(header.text)):
            continue
        # the guidance list directly under the heading belongs to the header
        # region: it extends the region for the physical reach test, while the
        # label text stays the heading line.
        region_bottom = header.box.y1
        if guidance:
            items = [b for b in blocks if b.id != header.id and is_item(b)
                     and b.box.y >= header.box.y1 - 1.0
                     and b.box.y <= header.box.y1 + config.max_gap_pt
                     and max(0.0, min(header.box.x1, b.box.x1) - max(header.box.x, b.box.x))
                         / max(1.0, min(header.box.width, b.box.width)) >= 0.55]
            bullet_lines = sum(1 for b in items for line in b.lines
                                if ITEM_RE.match(line.text.strip()))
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
        candidates.sort(key=lambda field: (round(field.box.y, 3), field.id))
        nearest_gap = candidates[0].box.y - region_bottom
        if nearest_gap > config.max_nearest_gap_pt:
            continue
        domain = []
        previous = None
        for field in candidates:
            boundary = False
            for other in blocks:
                if other.id == header.id or is_item(other):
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

def install_header_patch(guidance=True, unit=True):
    def patched(blocks, page_fields, config):
        return guidance_headers(blocks, page_fields, config, guidance=guidance, unit=unit)
    GS.column_header_fields = patched

def uninstall_header_patch():
    GS.column_header_fields = ORIG_HEADERS

# ------------------------------------------------------------------ scoring
def official_product():
    state = {}
    for gi, pi, iou in pairs:
        f, p = fields[gi], preds[pi]
        prod = whitespace(p.label_text) if p.label_text is not None else None
        gtl = whitespace(f.label) if f.label is not None else None
        ok = prod is not None and gtl is not None and normalized_equal(prod, gtl)
        state[p.id] = {"gid": f.id, "page": f.page_index, "type": f.field_type,
                       "gt": gtl, "product": prod, "product_ok": ok, "iou": iou}
    return state

PRODUCT = official_product()

def solve():
    result = solve_document("wohngeld-mz-2023", "pdf-text-layer",
                            production_fields(json.loads(RUN.read_text())),
                            observations, None, config=CONFIG)
    return {a.field_id: a for page in result.pages for a in page.assignments}

def block_lookup():
    per_page = {}
    for obs in observations:
        per_page.setdefault(obs.page_index, []).append(obs)
    out = {}
    for page, items in per_page.items():
        for block in B.build_blocks(items, B.BlockConfig()):
            out[(page, block.id)] = block
    return out

def header_domains_after(assignments):
    """Recompute the header domains with the patched header function."""
    page_fields, page_blocks = {}, {}
    for fid, a in assignments.items():
        page_fields.setdefault(a.page_index, []).append(
            type("F", (), {"id": fid, "page_index": a.page_index, "box": a.box})())
    for obs in observations:
        page_blocks.setdefault(obs.page_index, []).append(obs)
    domains = {}
    for page in page_fields:
        blocks = B.build_blocks(page_blocks[page], B.BlockConfig())
        columns = GS.column_header_fields(blocks, page_fields[page], CONFIG.column_config())
        by_id = {b.id: b for b in blocks}
        for bid, fids in columns.items():
            for fid in fids:
                domains[fid] = by_id[bid]
    return domains

def prose(text):
    return text is not None and (len(text) > 90 or word_count(text) >= 12)

def nearest_print_block(blocks, field, predicate):
    best = None
    for b in blocks:
        if not predicate(b):
            continue
        if not (b.box.y <= field.box.y1 - 1 and b.box.y1 <= field.box.y + 0.5):
            continue
        if b.box.y1 > field.box.y + 2:
            continue
        overlap_y = max(0.0, min(b.box.y1, field.box.y1) - max(b.box.y, field.box.y))
        if overlap_y < 0.4 * min(b.box.height, field.box.height):
            continue
        gap = max(0.0, field.box.y - b.box.y1)
        if best is None or gap < best[0]:
            best = (gap, b)
    return best[1] if best else None

def same_row_caption(blocks, field):
    best = None
    for b in blocks:
        if is_item(b) or is_unit(b):
            continue
        if not is_heading_like(b.text) or word_count(b.text) > 8:
            continue
        overlap_y = max(0.0, min(b.box.y1, field.box.y1) - max(b.box.y, field.box.y))
        if overlap_y < 0.5 * min(b.box.height, field.box.height):
            continue
        if b.box.y1 > field.box.y + 2 or b.box.y > field.box.y1:
            continue
        distance = abs(b.box.x - field.box.x) if b.box.x1 <= field.box.x else abs(b.box.x - field.box.x1)
        if best is None or distance < best[0]:
            best = (distance, b)
    return best[1] if best else None

def apply_variant(name, assignments, blocks_by_page, domains, flags):
    out = {}
    for fid, a in assignments.items():
        label = a.label
        status = a.status
        evidence = a.evidence or {}
        page_blocks = blocks_by_page.get(a.page_index, [])
        chosen = evidence.get("blockId")
        header = domains.get(fid)
        if flags.get("header_ownership") and header is not None and chosen != header.id:
            inside = fid in [f for f in domains if domains[f] is header]
            if inside:
                label, status = header.text, "assigned"
                chosen = header.id
        if flags.get("instruction") and prose(label):
            replacement = header
            if replacement is None:
                replacement = same_row_caption(page_blocks, a)
            if replacement is not None and not prose(replacement.text):
                label, status, chosen = replacement.text, "assigned", replacement.id
        if flags.get("glyph"):
            match = re.match(r"^([A-Z]) (.+)$", label or "")
            if match:
                rest = match.group(2)
                if any(norm(b.text) == norm(rest) for b in page_blocks):
                    label = rest
        if flags.get("option_pair") and a.field_type == "checkbox":
            right = None
            for b in page_blocks:
                if b.box.x < a.box.x1 - 1:
                    continue
                if b.box.x - a.box.x1 > 26:
                    continue
                overlap_y = max(0.0, min(b.box.y1, a.box.y1) - max(b.box.y, a.box.y))
                if overlap_y < 0.5 * min(b.box.height, a.box.height):
                    continue
                if word_count(b.text) == 1 and norm(b.text) in ("ja", "nein"):
                    right = b
                    break
            if right is not None:
                label = right.text
        out[fid] = {"label": label, "status": status,
                    "gt": PRODUCT.get(fid, {}).get("gt"),
                    "product": PRODUCT.get(fid, {}).get("product"),
                    "product_ok": PRODUCT.get(fid, {}).get("product_ok"),
                    "page": PRODUCT.get(fid, {}).get("page"),
                    "gid": PRODUCT.get(fid, {}).get("gid")}
    return out

def score(labels):
    s = {"matched": 0, "product_correct": 0, "variant_correct": 0,
         "fixed_vs_product": 0, "regressed_vs_product": 0,
         "unresolved": 0, "by_page": {}}
    for fid, row in labels.items():
        if row["gt"] is None:
            continue
        ok = row["label"] is not None and normalized_equal(whitespace(row["label"]), whitespace(row["gt"]))
        s["matched"] += 1
        s["product_correct"] += bool(row["product_ok"])
        s["variant_correct"] += bool(ok)
        s["fixed_vs_product"] += bool(ok and not row["product_ok"])
        s["regressed_vs_product"] += bool(row["product_ok"] and not ok)
        s["unresolved"] += row["label"] is None
        page = row["page"]
        bucket = s["by_page"].setdefault(page, {"matched": 0, "product_correct": 0,
                                               "variant_correct": 0, "fixed": 0, "regressed": 0})
        bucket["matched"] += 1
        bucket["product_correct"] += bool(row["product_ok"])
        bucket["variant_correct"] += bool(ok)
        bucket["fixed"] += bool(ok and not row["product_ok"])
        bucket["regressed"] += bool(row["product_ok"] and not ok)
    return s

def run_variant(name, flags, guidance=False, unit=False, block_patch=False):
    uninstall_block_patch(); uninstall_header_patch()
    if block_patch: install_block_patch()
    if guidance or unit: install_header_patch(guidance=guidance, unit=unit)
    assignments = solve()
    blocks_by_page = {}
    for obs in observations:
        blocks_by_page.setdefault(obs.page_index, []).append(obs)
    blocks_by_page = {p: B.build_blocks(v, B.BlockConfig()) for p, v in blocks_by_page.items()}
    domains = header_domains_after(assignments) if (guidance or unit or flags.get("header_ownership")) else {}
    labels = apply_variant(name, assignments, blocks_by_page, domains, flags)
    result = {"name": name, "flags": flags, "score": score(labels), "labels": labels}
    uninstall_block_patch(); uninstall_header_patch()
    return result

VARIANTS = [
    ("V0_baseline", {}, False, False, False),
    ("V1_header_stack", {}, False, False, True),
    ("V2_guidance_header", {}, True, True, False),
    ("V3_stack_guidance", {}, True, True, True),
    ("V4_stack_guidance_ownership", {"header_ownership": True}, True, True, True),
    ("V5_plus_instruction", {"header_ownership": True, "instruction": True}, True, True, True),
    ("V6_plus_option_hygiene", {"header_ownership": True, "instruction": True,
                                "glyph": True, "option_pair": True}, True, True, True),
]

results = []
for name, flags, guidance, unit, block_patch in VARIANTS:
    result = run_variant(name, flags, guidance=guidance, unit=unit, block_patch=block_patch)
    results.append(result)
    print(name, json.dumps(result["score"], ensure_ascii=False), flush=True)

summary = {"run": str(RUN), "gt": str(GT), "matchedPairs": len(pairs),
           "variants": [{"name": r["name"], "flags": r["flags"], "score": r["score"]} for r in results]}
OUT.write_text(json.dumps(summary, ensure_ascii=False, indent=1))
Path(str(OUT) + ".details.json").write_text(json.dumps({
    r["name"]: {fid: row for fid, row in r["labels"].items() if row["gt"] is not None}
    for r in results}, ensure_ascii=False, indent=1))
print("WROTE", OUT)
