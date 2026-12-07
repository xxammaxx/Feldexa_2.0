#!/usr/bin/env python3
"""FEX-DE field-type error analysis (task type-errors, 2026-12-07).

Recomputes the official one-to-one IoU>=0.5 matching and the v3 label
comparison against a product run, classifies every wrong field type, and
measures general type-rule scenarios including the strong-type gate.

Usage:
  python3 reports/fex-de/2026-12-07-fex-de-type-errors.py \
    --run <wohngeld-run.json> --gt <field-gt-v3.json> --out <out.json>

Evidence-only: reads the run and the reference, writes one JSON. No product
code, scorer, GT or threshold is modified.
"""
from __future__ import annotations
import argparse, hashlib, json, re, sys
from collections import Counter
from pathlib import Path

# ---------------------------------------------------------------- matching
def iou(a, b):
    ax, ay, aw, ah = a["x"], a["y"], a["width"], a["height"]
    bx, by, bw, bh = b["x"], b["y"], b["width"], b["height"]
    ix0, iy0 = max(ax, bx), max(ay, by)
    ix1, iy1 = min(ax + aw, bx + bw), min(ay + ah, by + bh)
    inter = max(0.0, ix1 - ix0) * max(0.0, iy1 - iy0)
    if inter <= 0:
        return 0.0
    union = aw * ah + bw * bh - inter
    return inter / union if union > 0 else 0.0

def match(gt_fields, sugs):
    cands = []
    for gi, g in enumerate(gt_fields):
        for si, s in enumerate(sugs):
            if s["pageIndex"] != g["pageIndex"]:
                continue
            v = iou(g["rect"], s["rect"])
            if v >= 0.5 - 1e-12:
                cands.append((v, gi, si))
    cands.sort(key=lambda t: (-t[0], t[1], t[2]))
    used_g, used_s, pairs = set(), set(), []
    for v, gi, si in cands:
        if gi in used_g or si in used_s:
            continue
        used_g.add(gi); used_s.add(si)
        pairs.append((gi, si, v))
    pairs.sort(key=lambda t: t[0])
    return pairs

# ---------------------------------------------------------------- labels
def fm_norm(s):
    s = re.sub(r"\s+", " ", s or "").strip().lower()
    s = s.replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
    s = re.sub(r"[^0-9a-z]+", " ", s)
    return re.sub(r"\s+", " ", s).strip()

def label_metrics(pairs, gt_fields, sugs):
    claims = correct = exact = 0
    for gi, si, _ in pairs:
        claim = (sugs[si].get("labelText") or "").strip()
        if not claim:
            continue
        claims += 1
        if fm_norm(claim) == fm_norm(gt_fields[gi]["label"]):
            correct += 1
        if re.sub(r"\s+", " ", claim).strip() == re.sub(r"\s+", " ", gt_fields[gi]["label"]).strip():
            exact += 1
    return {"claims": claims, "normalizedCorrect": correct,
            "accuracy": correct / len(pairs) if pairs else 0.0,
            "normalizedMatch": correct / claims if claims else 0.0,
            "exactMatch": exact / claims if claims else 0.0}

# ---------------------------------------------------------------- tokens
def toks(text):
    t = (text or "").lower().replace("\u00ad", "")
    t = t.replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")
    return [x for x in re.split(r"[^a-z0-9]+", t) if x]

# ---------------------------------------------------------------- strong-type scorer port (T403 qualification)
CHECKBOX_LABELS = {
 "weiblich","männlich","maennlich","divers","k.a.","ka","ledig","verheiratet","getrennt lebend",
 "geschieden","verwitwet","eingetragene lebenspartnerschaft","nichteheliche lebensgemeinschaft",
 "arbeitnehmer/in","selbständige/r","selbstaendige/r","beamter/beamtin",
 "student/in oder auszubildende/r","rentner/in oder pensionär/in","rentner/in oder pensionaer/in",
 "arbeitslos","aus sonstigen gründen nicht erwerbstätig","aus sonstigen gruenden nicht erwerbstaetig",
 "erstantrag","weiterleistungsantrag","erhöhungsantrag","erhoehungsantrag",
 "erhöhung der personenzahl","erhoehung der personenzahl","verringerung des einkommens",
 "erhöhung der miete","erhoehung der miete"}
PROSE_HEADS = {"wird","werden","ist","sind","haben","hat","wurde","wurden","falls","wenn","bitte",
               "ja","nein","wer","wie","was","wo","wann","kann","koennen"}

def fold(s):
    return s.lower().replace("ä","ae").replace("ö","oe").replace("ü","ue").replace("ß","ss")

def is_value_token(t):
    return t in ("hoehe","zahl","anzahl","cent") or t.endswith(
        ("miete","zahlung","betrag","einkommen","summe"))

def is_measurement_label(label, compact):
    f = fold(label)
    if "m²" in f or "m³" in f:
        return True
    toks_ = [t for t in compact.split(" ") if t]
    if any(t in ("quadratmeter","qm","m2") or t.endswith("flaeche") for t in toks_):
        return True
    return re.search(r"(^| )m 2( |$)", compact) is not None

def is_number_label(label, compact):
    if is_measurement_label(label, compact):
        return True
    if re.search(r"[,.!;:]", label):
        return False
    toks_ = [t for t in compact.split(" ") if t]
    if not toks_ or len(toks_) > 8:
        return False
    if toks_[0] in PROSE_HEADS:
        return False
    for i in range(len(toks_) - 1):
        if toks_[i].endswith("ung") and not is_value_token(toks_[i]) and toks_[i+1] in ("der","des"):
            return False
    vt = [i for i, t in enumerate(toks_) if is_value_token(t)]
    if not vt:
        return False
    for i in vt:
        if toks_[i] == "hoehe" and i > 0 and toks_[i-1] == "in" and not any(
                is_value_token(x) for x in toks_[:i-1]):
            return False
    return True

def expected_type(label):
    if label is None:
        return None
    folded = re.sub(r"[^a-z0-9äöüß ]", " ", fold(label))
    compact = re.sub(r"\s+", " ", folded).strip()
    if "unterschrift" in compact:
        return "signature"
    if "datum" in compact or "geburtstag" in compact or "ab wann" in compact or compact == "wann":
        return "date"
    if is_number_label(label, compact):
        return "number"
    if compact in CHECKBOX_LABELS or compact == "ja" or compact == "nein" or \
       compact.startswith("ja,") or compact.startswith("nein,"):
        return "checkbox"
    return None

def compatible(expected, actual):
    return expected == actual or (expected == "text" and actual == "multiline")

def strong_stats(types, sugs, labels=None):
    strong, mism = 0, []
    for i, s in enumerate(sugs):
        lab = labels[i] if labels is not None else s.get("labelText")
        e = expected_type(lab)
        if e is None:
            continue
        strong += 1
        if not compatible(e, types[i]):
            mism.append({"sugId": s["id"], "expected": e, "actual": types[i], "label": lab})
    return {"strong": strong, "mismatches": mism,
            "rate": (len(mism) / strong if strong else 0.0)}

# ---------------------------------------------------------------- rule vocabulary
DATE_BLOCK = set("name vorname nachname familienname wer wen wem wo ort geburtsort wohnort "
                 "anschrift strasse familienstand staatsangehoerigkeit taetigkeit beruf".split())
AMOUNT_CUES = set("betrag summe hoehe hoch miete zahl anzahl brutto netto insgesamt monatlich "
                  "jaehrlich euro eur cent anteil prozent grad pflegegrad".split())
AMOUNT_SUFFIX = ("betrag","summe","miete","einkommen","entgelt","zahlung","grad","anzahl")
FREETEXT = set("anschrift strasse strassen hausnr hausnummer postleitzahl wohnungsnr plz grund".split())

def has_date_claim(label):
    j = " ".join(toks(label))
    return ("datum" in j) or ("geburtstag" in j) or ("wann" in j)

def date_head_decision(label):
    t = toks(label); j = " ".join(t)
    if not has_date_claim(label):
        return None
    idx = None
    for i, x in enumerate(t):
        if "datum" in x or "geburtstag" in x or x == "wann":
            idx = i; break
    if idx is None:
        return None
    for x in t[:idx]:
        if x in DATE_BLOCK:
            return False
    return True

def is_amount_caption(label):
    t = toks(label)
    if set(t) & AMOUNT_CUES:
        return True
    return any(x.endswith(AMOUNT_SUFFIX) for x in t)

def is_freetext_caption(label):
    t = toks(label); j = " ".join(t)
    if set(t) & FREETEXT:
        return True
    if "name und anschrift" in j:
        return True
    return False

def build_anchor(sugs):
    pairs_ab = {}
    for i, s in enumerate(sugs):
        a = s["rect"]
        if a["height"] >= 20:
            continue
        for j, o in enumerate(sugs):
            if o is s or o["pageIndex"] != s["pageIndex"]:
                continue
            b = o["rect"]
            if b["height"] < 20:
                continue
            ovx = min(a["x"] + a["width"], b["x"] + b["width"]) - max(a["x"], b["x"])
            if ovx < 0.8 * min(a["width"], b["width"]):
                continue
            gap = b["y"] - (a["y"] + a["height"])
            if 0 <= gap <= 3.0:
                pairs_ab[i] = j; break
    anchor = {}
    for i, j in pairs_ab.items():
        up, lo = sugs[i], sugs[j]
        block = None
        for cand in (up.get("labelText") or "", lo.get("labelText") or ""):
            jt = " ".join(toks(cand))
            parts = [p.strip() for p in re.split(r"[\n,]+", cand) if p.strip()]
            if "geburtsdatum" in jt and "geburtsort" in jt and len(parts) >= 2:
                block = parts; break
        if block:
            anchor[i] = block[0]; anchor[j] = block[1]
    return anchor

def unit_context_number(s, page_lines):
    a = s["rect"]; lab = (s.get("labelText") or "").strip()
    cx = a["x"] + a["width"] / 2
    for ln in page_lines.get(s["pageIndex"], []):
        j = " ".join(toks(ln["text"])); b = ln["rect"]
        if "%" in ln["text"]:
            if not lab:
                if (b["y"] + b["height"]) <= a["y"] + 2 and b["x"] <= cx <= b["x"] + b["width"]:
                    return True
                continue
            if a["width"] > 90:
                continue
            px = b["x"] + b["width"] / 2; py = b["y"] + b["height"] / 2
            if (a["x"] + a["width"] - 20) <= px <= (a["x"] + a["width"] + 15) and \
               a["y"] <= py <= (a["y"] + a["height"]):
                return True
            continue
        if "euro" in j or "eur" in j or "cent" in j:
            if lab:
                continue
            if (b["y"] + b["height"]) <= a["y"] + 2 and b["x"] <= cx <= b["x"] + b["width"]:
                return True
    return False

def classify_type(s, page_lines):
    """Gate-safe type rules (R8): never demote an existing date claim."""
    lab = s.get("labelText") or ""
    t = toks(lab); j = " ".join(t)
    if s["proposedType"] == "checkbox":
        return "checkbox"
    if any(x.startswith("unterschrif") or x == "namensangabe" for x in t):
        return "signature"
    if s["proposedType"] == "date":
        return "date"
    if date_head_decision(lab) is True:
        return "date"
    if is_amount_caption(lab):
        return "number"
    if unit_context_number(s, page_lines):
        return "number"
    if is_freetext_caption(lab):
        return "multiline"
    if ("falls ja" in j or "wenn ja" in j) and ("welche" in t or "welcher" in t):
        return "multiline"
    return "text"

def classify_type_anchor(s, anchor_label, page_lines):
    """R8 plus the stacked-header anchor ownership fix (D)."""
    lab = anchor_label
    t = toks(lab); j = " ".join(t)
    if s["proposedType"] == "checkbox":
        return "checkbox"
    if any(x.startswith("unterschrif") or x == "namensangabe" for x in t):
        return "signature"
    if anchor_label == s.get("labelText") and s["proposedType"] == "date":
        return "date"  # never demote outside an anchored stacked block
    if date_head_decision(lab) is True:
        return "date"
    if is_amount_caption(lab):
        return "number"
    if unit_context_number(s, page_lines):
        return "number"
    if is_freetext_caption(lab):
        return "multiline"
    if ("falls ja" in j or "wenn ja" in j) and ("welche" in t or "welcher" in t):
        return "multiline"
    return "text"

# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--gt", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    run = json.load(open(args.run, encoding="utf-8"))
    gt = json.load(open(args.gt, encoding="utf-8"))
    sugs = run["content"]["suggestions"]
    gt_fields = gt["fields"]
    pairs = match(gt_fields, sugs)
    page_lines = {p["pageIndex"]: p["lines"] for p in run.get("ocrDiagnostics", {}).get("pages", [])}

    same = sum(1 for gi, si, _ in pairs if gt_fields[gi]["type"] == sugs[si]["proposedType"])
    confusion = Counter((gt_fields[gi]["type"], sugs[si]["proposedType"]) for gi, si, _ in pairs)

    # additions vs the production baseline run (323 suggestions), by geometry
    add_set = set()
    baseline = None
    try:
        # optional sibling artifact: wohngeld-run.json in main-e2e-498
        bp = Path(args.run).parent.parent / "run-20261206-main-e2e-498" / "wohngeld-run.json"
        if bp.exists():
            baseline = json.load(open(bp, encoding="utf-8"))["content"]["suggestions"]
    except Exception:
        baseline = None
    if baseline is not None:
        for s in sugs:
            best = 0.0
            for b in baseline:
                if b["pageIndex"] == s["pageIndex"]:
                    best = max(best, iou(s["rect"], b["rect"]))
            if best < 0.5:
                add_set.add(s["id"])

    rows = []
    for gi, si, v in pairs:
        g, s = gt_fields[gi], sugs[si]
        if g["type"] == s["proposedType"]:
            continue
        pn = fm_norm(s.get("labelText") or "")
        gn = fm_norm(g.get("label") or "")
        rows.append({
            "gtId": g["id"], "sugId": s["id"], "page": g["pageIndex"] + 1,
            "gtType": g["type"], "predType": s["proposedType"], "iou": round(v, 4),
            "addition": s["id"] in add_set,
            "labelExactNormalized": pn == gn,
            "gtLabel": g.get("label", ""), "predLabel": s.get("labelText"),
            "gtRect": g["rect"], "predRect": s["rect"],
            "confidence": s.get("confidence"),
        })

    STACKED = {"p02-text-006","p02-text-012","p02-text-018","p02-text-024","p02-date-001"}
    NUM_QUANTITY = {"p05-numb-007","p05-numb-008","p05-numb-009","p05-numb-010"}
    NUM_UNIT = {"p02-numb-001","p02-numb-002"}
    DATE_QUESTION = {"p01-date-002"}
    DATE_ENUM = {"p02-text-038","p08-text-001","p05-mult-003","p05-mult-004"}

    for r in rows:
        gid, ok, gt, pt = r["gtId"], r["labelExactNormalized"], r["gtType"], r["predType"]
        if gid in STACKED:
            r["cause"], r["subcause"] = "label_ownership", "stacked_header_anchor"
        elif not ok:
            if not (r["predLabel"] or "").strip():
                r["cause"], r["subcause"] = "label_ownership", "missing_caption"
            elif r["page"] == 4 and pt == "multiline" and gt in ("text", "number"):
                r["cause"], r["subcause"] = "label_ownership", "table_cell_fragment"
            else:
                r["cause"], r["subcause"] = "label_ownership", "sibling_or_foreign_caption"
        elif {gt, pt} <= {"text", "multiline"}:
            r["cause"], r["subcause"] = "geometric_classification", "row_height_or_aspect"
        elif gid in NUM_QUANTITY:
            r["cause"], r["subcause"] = "insufficient_number_rule", "quantity_noun"
        elif gid in NUM_UNIT:
            r["cause"], r["subcause"] = "missing_semantic_evidence", "unit_or_percent_context"
        elif gid in DATE_QUESTION:
            r["cause"], r["subcause"] = "insufficient_date_rule", "question_word"
        elif gid in DATE_ENUM:
            r["cause"], r["subcause"] = "insufficient_date_rule", "multi_role_enumeration"
        else:
            r["cause"], r["subcause"] = "other", "other"

    anchor = build_anchor(sugs)
    labels = [s.get("labelText") for s in sugs]
    r8 = [classify_type(s, page_lines) for s in sugs]
    rr6 = []
    for s in sugs:  # aggressive R6: allow date demotion
        lab = s.get("labelText") or ""; t = toks(lab); j = " ".join(t)
        if s["proposedType"] == "checkbox": rr6.append("checkbox"); continue
        if any(x.startswith("unterschrif") or x == "namensangabe" for x in t):
            rr6.append("signature"); continue
        dh = date_head_decision(lab)
        if dh is True: rr6.append("date"); continue
        if is_amount_caption(lab): rr6.append("number"); continue
        if unit_context_number(s, page_lines): rr6.append("number"); continue
        if is_freetext_caption(lab): rr6.append("multiline"); continue
        if ("falls ja" in j or "wenn ja" in j) and ("welche" in t or "welcher" in t):
            rr6.append("multiline"); continue
        rr6.append("text")
    dd = [classify_type_anchor(s, anchor.get(i, s.get("labelText") or ""), page_lines)
          for i, s in enumerate(sugs)]
    anchored_labels = [anchor.get(i, s.get("labelText")) for i, s in enumerate(sugs)]
    relabel = {"s_p1_0025":"Familienstand","s_p1_0036":"Familienstand",
               "s_p1_0047":"Familienstand","s_p1_0050":"Derzeit ausgeübte Tätigkeit"}
    c_labels = [relabel.get(s["id"], s.get("labelText")) for s in sugs]

    def acc(types):
        return sum(1 for gi, si, _ in pairs if gt_fields[gi]["type"] == types[si])

    def fully(types):
        n = 0
        for gi, si, _ in pairs:
            g, s = gt_fields[gi], sugs[si]
            if g["type"] != types[si]:
                continue
            if g.get("labelRequired") and fm_norm(s.get("labelText") or "") != fm_norm(g.get("label")):
                continue
            n += 1
        return n

    def fixharm(types):
        f = h = 0
        for gi, si, _ in pairs:
            g, s = gt_fields[gi], sugs[si]
            if g["type"] == types[si] and g["type"] != s["proposedType"]: f += 1
            if g["type"] != types[si] and g["type"] == s["proposedType"]: h += 1
        return f, h

    add_rows = [r for r in rows if r["addition"]]
    add_total = sum(1 for gi, si, _ in pairs if sugs[si]["id"] in add_set)
    add_ok_before = sum(1 for gi, si, _ in pairs if sugs[si]["id"] in add_set and
                        gt_fields[gi]["type"] == sugs[si]["proposedType"])
    add_ok_r8 = sum(1 for gi, si, _ in pairs if sugs[si]["id"] in add_set and
                    gt_fields[gi]["type"] == r8[si])
    add_ok_d = sum(1 for gi, si, _ in pairs if sugs[si]["id"] in add_set and
                   gt_fields[gi]["type"] == dd[si])

    out = {
        "schemaVersion": 1,
        "task": "type-errors",
        "generatedAt": "2026-12-07",
        "inputs": {
            "run": str(args.run), "runSha256": hashlib.sha256(open(args.run,"rb").read()).hexdigest(),
            "gt": str(args.gt), "gtSha256": hashlib.sha256(open(args.gt,"rb").read()).hexdigest(),
            "suiteId": run.get("suiteId"), "engine": run.get("engine"),
            "evidenceClass": run.get("evidenceClass"),
        },
        "matching": {"gtFields": len(gt_fields), "predictions": len(sugs),
                     "matchedPairs": len(pairs), "unmatchedGt": len(gt_fields)-len(pairs),
                     "unmatchedPredictions": len(sugs)-len(pairs), "iouThreshold": 0.5},
        "labelComparison": label_metrics(pairs, gt_fields, sugs),
        "typeAccuracy": {"before": {"correct": same, "denominator": len(pairs),
                                     "value": same/len(pairs)},
                          "r8GateSafe": {"correct": acc(r8), "denominator": len(pairs),
                                          "value": acc(r8)/len(pairs)},
                          "r6AggressiveDateDemotion": {"correct": acc(rr6), "denominator": len(pairs),
                                                        "value": acc(rr6)/len(pairs)},
                          "dR8PlusStackedAnchor": {"correct": acc(dd), "denominator": len(pairs),
                                                    "value": acc(dd)/len(pairs)}},
        "fullyCorrect": {"before": fully([s["proposedType"] for s in sugs]),
                          "r8": fully(r8), "d": fully(dd), "denominator": len(gt_fields)},
        "confusionMatrix": [{"gtType": k[0], "predictedType": k[1], "count": v}
                            for k, v in sorted(confusion.items())],
        "wrongTypes": rows,
        "causeSummary": {
            "byPrimary": dict(Counter(r["cause"] for r in rows)),
            "byPrimaryAndConfusion": [
                {"cause": c, "gtType": gt, "predType": pt, "count": n}
                for (c, gt, pt), n in sorted(Counter((r["cause"], r["gtType"], r["predType"]) for r in rows).items())
            ],
            "bySubcause": dict(Counter(r["subcause"] for r in rows)),
        },
        "additions": {"geometricAdditions": len(add_set), "matchedAdditions": add_total,
                      "typeWrongBefore": len(add_rows), "typeCorrectBefore": add_ok_before,
                      "typeCorrectR8": add_ok_r8, "typeCorrectD": add_ok_d,
                      "wrongRows": add_rows},
        "strongType": {
            "gate": 0.05, "definition": "T403 qualification scorer _expectedType on the product label; "
            "compatible iff equal or text->multiline",
            "current": strong_stats([s["proposedType"] for s in sugs], sugs),
            "r8": strong_stats(r8, sugs),
            "r6": strong_stats(rr6, sugs),
            "d": strong_stats(dd, sugs, anchored_labels),
            "cR8PlusOwnerRelabel": strong_stats(r8, sugs, c_labels),
        },
        "fixHarm": {
            "r8": dict(zip(("fixes","harms"), fixharm(r8))),
            "r6": dict(zip(("fixes","harms"), fixharm(rr6))),
            "d": dict(zip(("fixes","harms"), fixharm(dd))),
        },
        "scenarioChanges": {
            "r8": {f"{a}->{b}": n for (a,b), n in Counter(
                (sugs[i]["proposedType"], r8[i]) for i in range(len(sugs)) if sugs[i]["proposedType"] != r8[i]).items()},
            "d": {f"{a}->{b}": n for (a,b), n in Counter(
                (sugs[i]["proposedType"], dd[i]) for i in range(len(sugs)) if sugs[i]["proposedType"] != dd[i]).items()},
        },
        "geometryEvidence": {
            "note": "GT text/multiline is not separable by the product height/aspect test",
            "matchedGtText": sum(1 for gi,_,_ in pairs if gt_fields[gi]["type"]=="text"),
            "matchedGtTextPassingMultilineTest": None,
            "matchedGtMultiline": sum(1 for gi,_,_ in pairs if gt_fields[gi]["type"]=="multiline"),
            "matchedGtMultilineFailingMultilineTest": None,
        },
    }
    def geom(rect):
        thr = max(2.2*10.0, 24.0)
        return rect["height"] >= thr-1e-9 and rect["width"] >= 80-1e-9 and rect["width"] < 8*rect["height"]
    out["geometryEvidence"]["matchedGtTextPassingMultilineTest"] = sum(
        1 for gi,_,_ in pairs if gt_fields[gi]["type"]=="text" and geom(gt_fields[gi]["rect"]))
    out["geometryEvidence"]["matchedGtMultilineFailingMultilineTest"] = sum(
        1 for gi,_,_ in pairs if gt_fields[gi]["type"]=="multiline" and not geom(gt_fields[gi]["rect"]))
    Path(args.out).write_text(json.dumps(out, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps({
        "matched": len(pairs), "typeBefore": same, "typeR8": acc(r8), "typeR6": acc(rr6),
        "typeD": acc(dd), "strongBefore": (len(out["strongType"]["current"]["mismatches"]),
        out["strongType"]["current"]["strong"]), "strongR8": (len(out["strongType"]["r8"]["mismatches"]),
        out["strongType"]["r8"]["strong"]), "additions": len(add_set)}, indent=1))

if __name__ == "__main__":
    main()
