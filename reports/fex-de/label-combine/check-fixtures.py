#!/usr/bin/env python3
"""RED/GREEN fixture checker for the label-combine Dart port spec.

Runs the pure rule predicates of 2026-12-07-label-combine-lab.py against the
fixture cases in dart-port-fixtures.json, then asserts the pinned-run
invariants (no GT loss, no proximity regression in the combined candidate,
type/strong targets) and that the candidate keeps ids and geometry.

Evidence only: no product code, scorer, GT or threshold is changed.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import sys
from pathlib import Path


def load_lab(path):
    spec = importlib.util.spec_from_file_location("label_combine_lab", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_sug(field_id, box, proposed_type, label):
    x0, y0, x1, y1 = box
    return {
        "id": field_id,
        "pageIndex": 0,
        "proposedType": proposed_type,
        "labelText": label,
        "_box": {"x0": x0, "y0": y0, "x1": x1, "y1": y1},
        "rect": {"x": x0, "y": y0, "width": x1 - x0, "height": y1 - y0},
    }


def make_line(text, box):
    x0, y0, x1, y1 = box
    return {"page": 0, "x0": x0, "y0": y0, "x1": x1, "y1": y1, "text": text}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lab", required=True)
    parser.add_argument("--fixtures", required=True)
    parser.add_argument("--summary", required=True)
    parser.add_argument("--run", required=True)
    parser.add_argument("--candidate", required=True)
    args = parser.parse_args()

    lab = load_lab(args.lab)
    fixtures = json.loads(Path(args.fixtures).read_text(encoding="utf-8"))
    failures = []
    checks = 0

    def check(name, actual, expected):
        nonlocal checks
        checks += 1
        if actual != expected:
            failures.append(f"{name}: expected {expected!r}, got {actual!r}")

    for case in fixtures["ruleC"]["cases"]:
        fn = getattr(lab, case["fn"])
        check(case["id"], fn(*case["input"]), case["expect"])

    for case in fixtures["ruleB"]["cases"]:
        header = {
            "box": {"x0": case["boxes"][0][0] - 10, "y0": case["boxes"][0][1] - 30,
                    "x1": case["boxes"][0][2], "y1": case["boxes"][0][1]},
            "lines": [{"text": text} for text in case["lines"]],
        }
        boxes = [{"x0": b[0], "y0": b[1], "x1": b[2], "y1": b[3]} for b in case["boxes"]]
        check(case["id"], lab.table_column_signature(header, boxes, case["pageWidth"]), case["expect"])

    for case in fixtures["ruleD"]["cases"]:
        sug = {"proposedType": case["productType"], "labelText": case["label"], "pageIndex": 0,
               "rect": {"x": 0, "y": 0, "width": 10, "height": 10}}
        check(case["id"], lab.classify_r8m(sug, {}), case["expect"])

    # rule C status guard: matched labels are never repaired; mismatched are.
    box = (100.0, 100.0, 110.0, 110.0)
    lines = [make_line("ja", (112.0, 100.0, 120.0, 110.0))]
    sug = make_sug("guard", box, "checkbox", "Dia")
    matched = lab.rule_c_candidates([sug], lines, {0: 595.32}, {"guard": "Dia"}, {"guard": "matched"})
    check("G-C-matched-not-repaired", bool(matched), False)
    mismatched = lab.rule_c_candidates([sug], lines, {0: 595.32}, {"guard": "Dia"}, {"guard": "mismatched"})
    check("G-C-mismatched-repaired", "guard" in mismatched and mismatched["guard"][0] == "ja", True)

    summary = json.loads(Path(args.summary).read_text(encoding="utf-8"))
    rows = {row["name"]: row["metrics"] for row in summary["ablation"]}
    pinned = fixtures["pinnedRun"]

    def num(name, path):
        current = rows[name]
        for key in path:
            current = current[key]
        return current

    check("pinned-baseline-gt", num("baseline", ["label", "gtCorrect"]), pinned["baseline"]["gtCorrect"])
    check("pinned-baseline-q", num("baseline", ["qualification", "matched"]), pinned["baseline"]["qualificationMatched"])
    check("pinned-baseline-ql", num("baseline", ["qualification", "labeled"]), pinned["baseline"]["qualificationLabeled"])
    for name, expected in pinned["rules"].items():
        check(f"pinned-{name}-gt", num(name, ["label", "gtCorrect"]), expected["gtCorrect"])
        check(f"pinned-{name}-fixes", num(name, ["label", "gtFixes"]), expected["gtFixes"])
        check(f"pinned-{name}-losses", len(num(name, ["label", "gtLosses"])), expected["gtLosses"])
        check(f"pinned-{name}-regressions", len(num(name, ["qualification", "regressions"])), expected["qualificationRegressions"])
    for name, key in (("Combined_strict", "combinedStrict"), ("Combined_semantic", "combinedSemantic")):
        expected = pinned[key]
        check(f"pinned-{name}-gt", num(name, ["label", "gtCorrect"]), expected["gtCorrect"])
        check(f"pinned-{name}-fixes", num(name, ["label", "gtFixes"]), expected["gtFixes"])
        check(f"pinned-{name}-losses", len(num(name, ["label", "gtLosses"])), expected["gtLosses"])
        check(f"pinned-{name}-q", num(name, ["qualification", "matched"]), expected["qualificationMatched"])
        check(f"pinned-{name}-ql", num(name, ["qualification", "labeled"]), expected["qualificationLabeled"])
        check(f"pinned-{name}-regressions", len(num(name, ["qualification", "regressions"])), expected["qualificationRegressions"])
        check(f"pinned-{name}-type", num(name, ["types", "correct"]), expected["typeCorrect"])
        check(f"pinned-{name}-type-harms", num(name, ["types", "harms"]), expected["typeHarms"])
        check(f"pinned-{name}-strong", num(name, ["strongType", "mismatches"]), expected["strongMismatches"])
        check(f"pinned-{name}-strong-n", num(name, ["strongType", "strong"]), expected["strong"])

    for addition in summary["candidate"]["ruleBAdditions"]:
        check(f"guard-B-add-domain-{addition['field']}", addition["domainSize"] >= pinned["ruleBAdditionsMinDomain"], True)
    for change in summary["candidate"]["labelChanges"]:
        if change["gtBefore"]:
            check(f"guard-no-gt-loss-{change['field']}", change["gtAfter"], True)

    run = json.loads(Path(args.run).read_text(encoding="utf-8"))["content"]["suggestions"]
    candidate = json.loads(Path(args.candidate).read_text(encoding="utf-8"))["content"]["suggestions"]
    check("geometry-suggestion-count", len(candidate), len(run))
    geometry_ok = True
    changed_keys = set()
    for before, after in zip(run, candidate):
        if before["id"] != after["id"] or before["pageIndex"] != after["pageIndex"] or before["rect"] != after["rect"]:
            geometry_ok = False
        changed_keys.update(k for k in before if before.get(k) != after.get(k))
    check("geometry-ids-rects", geometry_ok, True)
    check("geometry-only-label-type", sorted(changed_keys), ["labelText", "proposedType"])

    print(f"fixture checks: {checks - len(failures)}/{checks} passed")
    if failures:
        for failure in failures:
            print("FAIL", failure)
        sys.exit(1)
    print("all fixture and pinned-run invariants passed")


if __name__ == "__main__":
    main()
