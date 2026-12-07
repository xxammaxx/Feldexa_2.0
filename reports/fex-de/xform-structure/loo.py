"""Leave-one-family-out threshold check for the fill-only fallback."""
from __future__ import annotations

import argparse
import json
from collections import defaultdict
from pathlib import Path

import metric
import model
import evaluate_page0 as ev

FAMILIES = ("bafoeg", "buergergeld", "justiz", "rente", "wohngeld")
THRESHOLDS = (0.50, 0.55, 0.60, 0.65, 0.70)


def load_json(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def fill_stats(truth, filled):
    """Correct, wrong and unlabelled native-added fills."""
    pairs = metric.match(truth, filled)
    pi_to_gi = {pi: gi for gi, pi, _ in pairs}
    correct = wrong = unlabelled = 0
    for pi, field in enumerate(filled):
        if not field["id"].startswith("native-"):
            continue
        if not field["label"]:
            unlabelled += 1
            continue
        if pi in pi_to_gi:
            gt = truth[pi_to_gi[pi]]
            if (field["type"] == gt["type"] and gt["label"]
                    and metric.norm_label(field["label"]) == metric.norm_label(gt["label"])):
                correct += 1
                continue
        wrong += 1
    return correct, wrong, unlabelled


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--dev-run", required=True)
    parser.add_argument("--validation-run", required=True)
    parser.add_argument("--native", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    documents = ev.gt_documents(args.gt_root)
    native = load_json(args.native)
    cache = {}
    for fid, document in sorted(documents.items()):
        run = args.dev_run if document["_split"] == "development" else args.validation_run
        record = load_json(Path(run) / "forms" / f"{fid}.json")
        page = ev.control_page(record, document["pages"][0]["widthPt"],
                               document["pages"][0]["heightPt"])
        truth = [field for field in metric.gt_fields(document)
                 if field["pageIndex"] == 0]
        mask = [field for field in metric.pred_fields(record)
                if field["pageIndex"] == 0]
        merged = ev.merge(mask, ev.native_page0(fid, native))
        rows = {}
        for threshold in THRESHOLDS:
            filled = ev.relabel(merged, page, "fill", switch_min=threshold)
            scored = metric.score(truth, filled)
            scored["fillStats"] = fill_stats(truth, filled)
            rows[threshold] = scored
        cache[fid] = {"family": document["form"]["family"], "rows": rows}
    folds = {}
    for held in FAMILIES:
        training = [entry for entry in cache.values() if entry["family"] != held]
        best = None
        for threshold in THRESHOLDS:
            correct = sum(entry["rows"][threshold]["fillStats"][0] for entry in training)
            wrong = sum(entry["rows"][threshold]["fillStats"][1] for entry in training)
            # Net correct fills; a wrong fill is not free even though it cannot
            # lower the fully-correct count of an already-missing field.
            score = correct - wrong
            if best is None or score > best[1]:
                best = (threshold, score)
        held_rows = [entry["rows"][best[0]] for entry in cache.values()
                     if entry["family"] == held]
        aggregate = metric.aggregate(held_rows)
        folds[held] = {
            "chosenThreshold": best[0],
            "trainingFullyCorrect": {str(t): sum(entry["rows"][t]["fullyCorrect"]
                                                  for entry in training)
                                     for t in THRESHOLDS},
            "heldOut": {
                "gt": aggregate["gtFields"],
                "matched": aggregate["matched"],
                "fullyCorrect": aggregate["fullyCorrect"],
                "labelAccuracy": metric.rate(aggregate["labelAccuracy"]),
                "endToEndRecall": metric.rate(aggregate["endToEndRecall"]),
            },
        }
    payload = {"thresholds": list(THRESHOLDS), "folds": folds}
    Path(args.out).write_text(json.dumps(payload, indent=1, sort_keys=True) + "\n",
                              encoding="utf-8")
    print(json.dumps(payload, indent=1, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
