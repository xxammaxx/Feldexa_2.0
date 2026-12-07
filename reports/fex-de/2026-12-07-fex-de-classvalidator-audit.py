#!/usr/bin/env python3
"""Independent audit of the T403 classification reports (2026-12-07).

Recomputes the official one-to-one IoU>=0.5 matching, field-GT label accuracy,
per-page cluster counts, type accuracy and geometric additions directly from the
raw run and the v3 reference, then checks the three input reports for internal
consistency (ids, pages, geometry, expected/actual labels, cause counts, sibling
swaps, added-type cases).

Evidence only. Reads no product code and writes one JSON report.
"""
from __future__ import annotations
import argparse, hashlib, json, unicodedata
from collections import Counter, defaultdict
from pathlib import Path


def fold(text: str) -> str:
    return str(text).lower().replace("ä", "ae").replace("ö", "oe").replace("ü", "ue").replace("ß", "ss")


def normalize_label(value) -> str:
    """Official _normalizeLabel semantics (letters/digits only, folded)."""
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


def box(rect):
    return (rect["x"], rect["y"], rect["x"] + rect["width"], rect["y"] + rect["height"])


def iou(a, b) -> float:
    ix0, iy0 = max(a[0], b[0]), max(a[1], b[1])
    ix1, iy1 = min(a[2], b[2]), min(a[3], b[3])
    iw, ih = max(0.0, ix1 - ix0), max(0.0, iy1 - iy0)
    inter = iw * ih
    if inter <= 0:
        return 0.0
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def match_pairs(gt_fields, predictions):
    cands = []
    for gi, g in enumerate(gt_fields):
        for pi, p in enumerate(predictions):
            if p["pageIndex"] != g["pageIndex"]:
                continue
            score = iou(box(g["rect"]), box(p["rect"]))
            if score >= 0.5 - 1e-12:
                cands.append((-score, gi, pi))
    cands.sort()
    used_g, used_p, pairs = set(), set(), []
    for neg, gi, pi in cands:
        if gi in used_g or pi in used_p:
            continue
        used_g.add(gi)
        used_p.add(pi)
        pairs.append((gi, pi, -neg))
    return pairs


def close_box(a, b, tol=0.011) -> bool:
    return all(abs(x - y) <= tol for x, y in zip(a, b))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--gt", required=True)
    ap.add_argument("--inventory", required=True)
    ap.add_argument("--cluster", required=True)
    ap.add_argument("--type", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    run = json.loads(Path(args.run).read_text())
    gt = json.loads(Path(args.gt).read_text())
    inv = json.loads(Path(args.inventory).read_text())
    clu = json.loads(Path(args.cluster).read_text())
    typ = json.loads(Path(args.type).read_text())

    preds = run["content"]["suggestions"]
    gts = gt["fields"]
    for p in preds:
        p["_box"] = box(p["rect"])
    for g in gts:
        g["_box"] = box(g["rect"])
    pred_by_id = {p["id"]: p for p in preds}
    gt_by_id = {g["id"]: g for g in gts}
    pair_by_pi = {pi: (gi, v) for gi, pi, v in match_pairs(gts, preds)}
    pair_by_gi = {gi: (pi, v) for gi, pi, v in match_pairs(gts, preds)}
    pairs = match_pairs(gts, preds)

    checks = []
    def check(name, ok, detail):
        checks.append({"check": name, "status": "PASS" if ok else "FAIL", "detail": detail})

    # ---- core matching -----------------------------------------------------
    correct_sids = set()
    wrong_pairs = []
    for gi, pi, v in pairs:
        g, p = gts[gi], preds[pi]
        ok = bool(g.get("label")) and normalize_label(g["label"]) == normalize_label(p.get("labelText"))
        if ok:
            correct_sids.add(p["id"])
        else:
            wrong_pairs.append({"gt": g["id"], "sug": p["id"], "page": g["pageIndex"] + 1,
                                "gtType": g["type"], "predType": p["proposedType"]})
    check("matching.pairs", len(pairs) == 365, {"pairs": len(pairs),
          "unmatchedGt": len(gts) - len({g for g, _, _ in [(g, p, v) for g, p, v in pairs]}),
          "unmatchedPred": len(preds) - len(pairs)})
    check("label.correct", len(correct_sids) == 272, {"correct": len(correct_sids), "wrong": len(wrong_pairs)})

    per_page = {}
    for page in range(8):
        gis = [gi for gi, g in enumerate(gts) if g["pageIndex"] == page]
        matched = [gi for gi in gis if gi in pair_by_gi]
        wrong = [gi for gi in matched
                 if not (bool(gts[gi].get("label")) and normalize_label(gts[gi]["label"]) == normalize_label(preds[pair_by_gi[gi][0]].get("labelText")))]
        per_page[page + 1] = {"gt": len(gis), "matched": len(matched), "wrong": len(wrong),
                              "missing": len(gis) - len(matched), "correct": len(matched) - len(wrong)}

    # ---- inventory 43 + 12 -------------------------------------------------
    inv_issues = []
    for f in inv["inventory"]["wrong43"]["fields"]:
        sid, gid = f["fieldId"], f.get("gtFieldId")
        p = pred_by_id.get(sid)
        if not p:
            inv_issues.append([sid, "missing suggestion"]); continue
        if f.get("actualLabel") != p.get("labelText"):
            inv_issues.append([sid, "actual label", f.get("actualLabel"), p.get("labelText")])
        if f.get("page") != p["pageIndex"] + 1:
            inv_issues.append([sid, "page"])
        if f.get("proposedType") != p["proposedType"]:
            inv_issues.append([sid, "type"])
        if not close_box(p["_box"], (f["geometry"]["x"], f["geometry"]["y"],
                                     f["geometry"]["x"] + f["geometry"]["width"],
                                     f["geometry"]["y"] + f["geometry"]["height"])):
            inv_issues.append([sid, "geometry"])
        if gid is not None:
            g = gt_by_id.get(gid)
            if g is None:
                inv_issues.append([sid, "missing gt", gid]); continue
            if f.get("gtLabel") != g.get("label"):
                inv_issues.append([sid, "gt label"])
            if not close_box(g["_box"], (f["gtGeometry"]["x"], f["gtGeometry"]["y"],
                                         f["gtGeometry"]["x"] + f["gtGeometry"]["width"],
                                         f["gtGeometry"]["y"] + f["gtGeometry"]["height"])):
                inv_issues.append([sid, "gt geometry"])
            pi = preds.index(p)
            if pair_by_pi.get(pi, (None,))[0] != gts.index(g):
                inv_issues.append([sid, "not the one-to-one pair", gid])
    check("inventory.wrong43", not inv_issues, {"records": len(inv["inventory"]["wrong43"]["fields"]), "issues": inv_issues})

    inv12_issues = []
    for f in inv["inventory"]["unlabeled12"]["fields"]:
        sid, gid = f["fieldId"], f.get("gtFieldId")
        p = pred_by_id.get(sid)
        if not p:
            inv12_issues.append([sid, "missing suggestion"]); continue
        if p.get("labelText") is not None:
            inv12_issues.append([sid, "unexpected label", p.get("labelText")])
        g = gt_by_id.get(gid)
        if g is None:
            inv12_issues.append([sid, "missing gt", gid]); continue
        if f.get("gtLabel") != g.get("label"):
            inv12_issues.append([sid, "gt label"])
        pi = preds.index(p)
        if pair_by_pi.get(pi, (None,))[0] != gts.index(g):
            inv12_issues.append([sid, "not the one-to-one pair", gid])
    check("inventory.unlabeled12", not inv12_issues, {"records": 12, "issues": inv12_issues})
    check("inventory.causeCounts",
          dict(Counter(f["cause"] for f in inv["inventory"]["wrong43"]["fields"])) == inv["inventory"]["wrong43"]["causeCounts"]
          and dict(Counter(f["cause"] for f in inv["inventory"]["unlabeled12"]["fields"])) == inv["inventory"]["unlabeled12"]["causeCounts"],
          {"wrong43": dict(Counter(f["cause"] for f in inv["inventory"]["wrong43"]["fields"])),
           "unlabeled12": dict(Counter(f["cause"] for f in inv["inventory"]["unlabeled12"]["fields"]))})

    # ---- inventory siblings ------------------------------------------------
    sib_issues = []
    for c in inv["siblingOwnership"]["cases"]:
        sid, gid = c["suggestionId"], c["gtFieldId"]
        p, g = pred_by_id.get(sid), gt_by_id.get(gid)
        if p is None or g is None:
            sib_issues.append([sid, "missing"]); continue
        if c.get("actualLabel") != p.get("labelText"):
            sib_issues.append([sid, "actual"])
        if c.get("expectedGtLabel") != g.get("label"):
            sib_issues.append([sid, "expected"])
        owner = gt_by_id.get(c["borrowedGtOwner"]["fieldId"])
        if owner is None or normalize_label(owner.get("label")) != normalize_label(p.get("labelText")):
            sib_issues.append([sid, "borrowed owner label"])
        gi, pi = gts.index(g), preds.index(p)
        if pair_by_pi.get(pi, (None,))[0] != gi:
            sib_issues.append([sid, "not the one-to-one pair"])
        if normalize_label(g.get("label")) == normalize_label(p.get("labelText")):
            sib_issues.append([sid, "not GT-wrong before"])
    check("inventory.siblings7", len(inv["siblingOwnership"]["cases"]) == 7 and not sib_issues,
          {"cases": len(inv["siblingOwnership"]["cases"]), "issues": sib_issues,
           "measured": inv["siblingOwnership"]["measured"]})

    # ---- cluster per-field status -----------------------------------------
    cluster_issues = []
    for page_key, expected_pages in (("3", 4), ("5", 6), ("7", 8)):
        wrong_ids, missing_ids = set(), set()
        for e in clu["perField"][page_key]:
            g = gt_by_id[e["id"]]
            gi = gts.index(g)
            real_wrong = gi in pair_by_gi and not (bool(g.get("label")) and
                         normalize_label(g["label"]) == normalize_label(preds[pair_by_gi[gi][0]].get("labelText")))
            real_missing = gi not in pair_by_gi
            reported_wrong = e["status"] == "wrong"
            reported_missing = e["status"] == "missing"
            if real_wrong != reported_wrong:
                cluster_issues.append([e["id"], "wrong status", real_wrong, e["status"]])
            if real_missing != reported_missing:
                cluster_issues.append([e["id"], "missing status", real_missing, e["status"]])
            if real_wrong:
                wrong_ids.add(e["id"])
            if real_missing:
                missing_ids.add(e["id"])
        c = clu["clusters"][f"page{expected_pages}"]
        if (c["wrong"], c["missing"], c["correct"], c["matched"], c["gtFields"]) != (
                len(wrong_ids), len(missing_ids), per_page[expected_pages]["correct"],
                per_page[expected_pages]["matched"], per_page[expected_pages]["gt"]):
            cluster_issues.append([f"page{expected_pages}", "cluster counts", c, per_page[expected_pages]])
    check("cluster.page4_6_8", not cluster_issues, {"issues": cluster_issues,
          "counts": {p: per_page[p] for p in (4, 6, 8)}})

    # ---- type accuracy / wrong list ---------------------------------------
    wrong_types = []
    type_correct = 0
    for gi, pi, v in pairs:
        g, p = gts[gi], preds[pi]
        if g["type"] == p["proposedType"]:
            type_correct += 1
        else:
            wrong_types.append([g["id"], p["id"], g["type"], p["proposedType"]])
    reported = [[r["gtId"], r["sugId"], r["gtType"], r["predType"]] for r in typ["wrongTypes"]]
    check("type.accuracy", type_correct == 285 and len(wrong_types) == 80 and sorted(wrong_types) == sorted(reported),
          {"typeCorrect": type_correct, "wrong": len(wrong_types), "listMatches": sorted(wrong_types) == sorted(reported)})
    cm = Counter((gts[gi]["type"], preds[pi]["proposedType"]) for gi, pi, _ in pairs)
    reported_cm = {(r["gtType"], r["predictedType"]): r["count"] for r in typ["confusionMatrix"]}
    check("type.confusion", dict(cm) == reported_cm,
          {"confusion": {f"{a}|{b}": n for (a, b), n in cm.items()}})

    # ---- geometric additions ----------------------------------------------
    baseline_path = Path(args.run).parent.parent / "run-20261206-main-e2e-498" / "wohngeld-run.json"
    additions = None
    if baseline_path.exists():
        base_preds = json.loads(baseline_path.read_text())["content"]["suggestions"]
        add_ids = set()
        lost_base = 0
        for p in preds:
            best = max([iou(box(p["rect"]), box(b["rect"])) for b in base_preds if b["pageIndex"] == p["pageIndex"]] or [0.0])
            if best < 0.5:
                add_ids.add(p["id"])
        for b in base_preds:
            best = max([iou(box(b["rect"]), box(p["rect"])) for p in preds if p["pageIndex"] == b["pageIndex"]] or [0.0])
            if best < 0.5:
                lost_base += 1
        add_matched = [(gi, pi) for gi, pi, _ in pairs if preds[pi]["id"] in add_ids]
        add_wrong = [(gts[gi]["id"], preds[pi]["id"], gts[gi]["type"], preds[pi]["proposedType"])
                     for gi, pi in add_matched if gts[gi]["type"] != preds[pi]["proposedType"]]
        reported_add = [(r["gtId"], r["sugId"], r["gtType"], r["predType"]) for r in typ["additions"]["wrongRows"]]
        additions = {"additions": len(add_ids), "matched": len(add_matched),
                     "wrong": len(add_wrong), "baselineLost": lost_base,
                     "wrongListMatches": sorted(add_wrong) == sorted(reported_add),
                     "reported": typ["additions"]["geometricAdditions"]}
    check("type.additions", additions is not None and additions["additions"] == 48
          and additions["matched"] == 48 and additions["wrong"] == 9
          and additions["baselineLost"] == 0 and additions["wrongListMatches"],
          additions or {"baseline": str(baseline_path), "exists": False})

    out = {
        "schemaVersion": 1,
        "task": "class-validator",
        "run": str(args.run),
        "runSha256": hashlib.sha256(Path(args.run).read_bytes()).hexdigest(),
        "gtSha256": hashlib.sha256(Path(args.gt).read_bytes()).hexdigest(),
        "matchedPairs": len(pairs),
        "labelCorrect": len(correct_sids),
        "labelWrong": len(wrong_pairs),
        "typeCorrect": type_correct,
        "perPage": per_page,
        "checks": checks,
        "allChecksPass": all(c["status"] == "PASS" for c in checks),
    }
    Path(args.out).write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    print(json.dumps({"matched": len(pairs), "labelCorrect": len(correct_sids), "labelWrong": len(wrong_pairs),
                      "typeCorrect": type_correct, "allChecksPass": out["allChecksPass"],
                      "checks": {c["check"]: c["status"] for c in checks}}, indent=1))


if __name__ == "__main__":
    main()
