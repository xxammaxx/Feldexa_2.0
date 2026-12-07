"""Compare the local metric reproduction with every official metrics file."""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import metric


def load_json(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def pair_map(pair):
    return {"numerator": pair[0], "denominator": pair[1], "value":
            pair[0] / pair[1] if pair[1] else 0.0}


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--dev-run", required=True)
    parser.add_argument("--validation-run", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    gt_root = Path(args.gt_root)
    mismatches = []
    checked = 0
    for split in ("development", "validation"):
        run = args.dev_run if split == "development" else args.validation_run
        for gt_path in sorted((gt_root / split).glob("*.json")):
            document = load_json(gt_path)
            fid = document["form"]["id"]
            record = load_json(Path(run) / "forms" / f"{fid}.json")
            official = load_json(gt_root / "metrics" / f"{fid}.metrics.json")
            local = metric.score(metric.gt_fields(document),
                                 metric.pred_fields(record))
            expected = {
                "matched": official["matching"]["matchedPairs"],
                "unmatchedGt": official["matching"]["unmatchedGt"],
                "predictions": official["matching"]["predictions"],
            }
            for name, key in (("labelAccuracy", "accuracy"),
                              ("coverage", "coverage"),
                              ("endToEndRecall", "endToEndRecall"),
                              ("precision", "precision"),
                              ("exactMatch", "exactMatch"),
                              ("normalizedMatch", "normalizedMatch")):
                expected[name] = [official["labels"][key]["numerator"],
                                  official["labels"][key]["denominator"]]
            expected["sameType"] = official["types"]["correct"]
            expected["fullyCorrect"] = official["counts"]["fullyCorrect"]["count"]
            for name, value in expected.items():
                local_value = local[name]
                if local_value != value:
                    mismatches.append({"form": fid, "metric": name,
                                       "official": value, "local": local_value})
            checked += 1
    payload = {"formsChecked": checked, "mismatches": mismatches,
               "status": "PASS" if not mismatches else "FAIL"}
    Path(args.out).write_text(json.dumps(payload, indent=1, sort_keys=True) + "\n",
                              encoding="utf-8")
    print(f"forms={checked} mismatches={len(mismatches)}")
    return 0 if not mismatches else 1


if __name__ == "__main__":
    raise SystemExit(main())
