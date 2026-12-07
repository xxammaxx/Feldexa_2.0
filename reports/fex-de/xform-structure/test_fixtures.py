"""RED/GREEN fixture test for the ownership prototype (evidence tool)."""
from __future__ import annotations

import json
import sys
from pathlib import Path

import model


def run_fixture(fixture):
    page = fixture["page"]
    fields = [{"id": item["id"], "pageIndex": item.get("pageIndex", 0),
               "rect": (item["rect"]["x"], item["rect"]["y"],
                        item["rect"]["width"], item["rect"]["height"]),
               "type": item["type"], "label": item["label"]}
              for item in page["fields"]]
    labels = model.relabel(fields, page, mode="guard")
    return labels


def main():
    root = Path(__file__).resolve().parent
    data = json.loads((root / "fixtures.json").read_text(encoding="utf-8"))
    failures = []
    for fixture in data["fixtures"]:
        got = run_fixture(fixture)
        expected = fixture["expected"]
        for field_id, value in expected.items():
            if model.norm_text(got.get(field_id) or "") != model.norm_text(value):
                failures.append({
                    "fixture": fixture["name"], "kind": fixture["kind"],
                    "field": field_id, "expected": value,
                    "got": got.get(field_id)})
    if failures:
        print(json.dumps({"status": "FAIL", "failures": failures},
                         ensure_ascii=False, indent=1))
        return 1
    print(json.dumps({"status": "PASS", "fixtures": len(data["fixtures"])},
                     ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
