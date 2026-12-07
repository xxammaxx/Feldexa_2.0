"""Page-0 ownership evaluation over all 39 forms (evidence tool).

Every retained corpus prediction record carries a production ML Kit control
recognition of page 0 (`ocrControl`). That is the exact OCR signal the
production analysis sees (text, rectangle, confidence and word boxes). This
tool re-labels the page-0 field inventory with the prototype and scores it
against the independent GT with the official metric.

The control record does not carry word boxes; the checkbox option rule then
uses a proportional word split inside the line rectangle, the product's
documented fallback when element boxes are unavailable.
"""
from __future__ import annotations

import argparse
import json
from collections import defaultdict
from pathlib import Path

import metric
import model

GT_TYPE = {"radio": "checkbox", "choice": "text"}


def load_json(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def gt_documents(gt_root):
    documents = {}
    for split in ("development", "validation"):
        for path in sorted((Path(gt_root) / split).glob("*.json")):
            document = load_json(path)
            document["_split"] = split
            documents[document["form"]["id"]] = document
    return documents


def proportional_words(line):
    """Split a control line into proportional word boxes (fallback signal)."""
    text = line.get("text") or ""
    tokens = text.split()
    if not tokens:
        return []
    rect = line["rect"]
    box = (float(rect["x"]), float(rect["y"]),
           float(rect["width"]), float(rect["height"]))
    total = sum(len(token) + 1 for token in tokens)
    x = box[0]
    words = []
    for token in tokens:
        width = box[2] * (len(token) + 1) / max(1, total)
        words.append({"text": token,
                      "rect": {"x": x, "y": box[1], "width": max(1.0, width - 0.5),
                               "height": box[3]}})
        x += width
    return words


def control_page(record, page_width, page_height):
    control = record.get("ocrControl") or {}
    labels = []
    for line in control.get("lines") or []:
        labels.append({"text": line.get("text") or "",
                       "rect": line["rect"],
                       "confidence": line.get("confidence") or 0.0,
                       "words": proportional_words(line)})
    return {"labels": labels, "pageWidthPt": page_width,
            "pageHeightPt": page_height}


def native_page0(fid, native):
    result = []
    for index, widget in enumerate(native.get(fid, {}).get("rects", [])):
        if widget["pageIndex"] != 0:
            continue
        x, y, w, h = widget["rect"]
        if w < 0:
            x, w = x + w, -w
        if h < 0:
            y, h = y + h, -h
        result.append({"id": f"native-{index}", "pageIndex": 0,
                       "rect": (float(x), float(y), float(w), float(h)),
                       "type": GT_TYPE.get(widget["type"], widget["type"]),
                       "label": None})
    return result


def merge(mask, native):
    result = list(mask)
    for item in native:
        if any(metric.iou(item["rect"], other["rect"]) >= 0.5 for other in mask):
            continue
        result.append(item)
    return result


def relabel(fields, page, mode, **kwargs):
    prepared = [dict(field) for field in fields]
    for field in prepared:
        field["rect"] = tuple(field["rect"])
    labels = model.relabel(prepared, page, mode=mode, **kwargs)
    result = []
    for field in fields:
        item = dict(field)
        item["label"] = labels.get(field["id"], field.get("label"))
        result.append(item)
    return result


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--dev-run", required=True)
    parser.add_argument("--validation-run", required=True)
    parser.add_argument("--native", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--switch-min", type=float, default=0.60)
    parser.add_argument("--margin", type=float, default=0.08)
    args = parser.parse_args(argv)
    documents = gt_documents(args.gt_root)
    native = load_json(args.native)
    forms = []
    for fid, document in sorted(documents.items()):
        run = args.dev_run if document["_split"] == "development" else args.validation_run
        record = load_json(Path(run) / "forms" / f"{fid}.json")
        page = control_page(record, document["pages"][0]["widthPt"],
                            document["pages"][0]["heightPt"])
        truth = [field for field in metric.gt_fields(document)
                 if field["pageIndex"] == 0]
        mask = [field for field in metric.pred_fields(record)
                if field["pageIndex"] == 0]
        merged = merge(mask, native_page0(fid, native))
        scenarios = {
            "mask_current": mask,
            "mask_guard": relabel(mask, page, "guard",
                                  switch_min=args.switch_min, margin=args.margin),
            "mask_all": relabel(mask, page, "all"),
            "merged_current": merged,
            "merged_guard": relabel(merged, page, "guard",
                                    switch_min=args.switch_min, margin=args.margin),
            "merged_fill": relabel(merged, page, "fill",
                                   switch_min=args.switch_min, margin=args.margin),
        }
        form = {"id": fid, "family": document["form"]["family"],
                "split": document["_split"], "scenarios": {}}
        for name, fields in scenarios.items():
            form["scenarios"][name] = metric.score(truth, fields)
        forms.append(form)
    families = defaultdict(list)
    for form in forms:
        families[form["family"]].append(form)
    output = {"forms": forms, "families": {}, "total": {},
              "settings": {"switchMin": args.switch_min, "margin": args.margin}}
    for family, rows in sorted(families.items()):
        output["families"][family] = {
            name: metric.aggregate([row["scenarios"][name] for row in rows])
            for name in rows[0]["scenarios"]}
    for name in forms[0]["scenarios"] if forms else []:
        output["total"][name] = metric.aggregate(
            [form["scenarios"][name] for form in forms])
    Path(args.out).write_text(json.dumps(output, indent=1, sort_keys=True) + "\n",
                              encoding="utf-8")
    print(f"forms={len(forms)} wrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
