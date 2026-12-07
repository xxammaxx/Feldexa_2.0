"""Evaluate the ownership prototype and the native+mask inventory (evidence).

Inputs are production prediction records (with the opt-in `productionOcr`
capture) and the independent GT for scoring only. The prototype itself reads
only OCR geometry/text/confidence and field rectangles.
"""
from __future__ import annotations

import argparse
import json
import os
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
        directory = Path(gt_root) / split
        if not directory.is_dir():
            continue
        for path in sorted(directory.glob("*.json")):
            document = load_json(path)
            document["_split"] = split
            documents[document["form"]["id"]] = document
    return documents


def pred_fields(record):
    return metric.pred_fields(record)


def native_fields(fid, native, page_sizes):
    result = []
    for index, widget in enumerate(native.get(fid, {}).get("rects", [])):
        box = widget["rect"]
        x, y, w, h = box
        if w < 0:
            x, w = x + w, -w
        if h < 0:
            y, h = y + h, -h
        result.append({
            "id": f"native-{index}",
            "pageIndex": widget["pageIndex"],
            "rect": (float(x), float(y), float(w), float(h)),
            "type": GT_TYPE.get(widget["type"], widget["type"]),
            "label": None,
            "native": True,
        })
    return result


def merge(mask, native):
    merged = list(mask)
    for item in native:
        if any(item["pageIndex"] == other["pageIndex"]
               and metric.iou(item["rect"], other["rect"]) >= 0.5
               for other in mask):
            continue
        merged.append(item)
    return merged


def page_payload(record, page_index):
    """OCR observations the production analysis consumed on one page."""
    ocr = record.get("productionOcr") or {}
    for page in ocr.get("pages", []):
        if page.get("pageIndex") == page_index:
            return page
    return {"labels": [], "pageWidthPt": 595.0, "pageHeightPt": 842.0}


def relabel(fields, record, mode, **kwargs):
    by_page = defaultdict(list)
    for field in fields:
        by_page[field["pageIndex"]].append(field)
    labels = {}
    for page_index, page_fields in by_page.items():
        payload = page_payload(record, page_index)
        page_fields = [dict(field) for field in page_fields]
        for field in page_fields:
            field["rect"] = tuple(field["rect"])
        labels.update(model.relabel(page_fields, payload, mode=mode, **kwargs))
    result = []
    for field in fields:
        item = dict(field)
        item["label"] = labels.get(field["id"], field.get("label"))
        result.append(item)
    return result


def rows_for(doc, fields):
    truth = metric.gt_fields(doc)
    return metric.score(truth, fields)


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--capture-run", required=True)
    parser.add_argument("--native", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--switch-min", type=float, default=0.60)
    parser.add_argument("--margin", type=float, default=0.08)
    args = parser.parse_args(argv)

    documents = gt_documents(args.gt_root)
    native = load_json(args.native)
    forms_dir = Path(args.capture_run) / "forms"
    results = []
    for path in sorted(forms_dir.glob("*.json")):
        record = load_json(path)
        fid = record["form"]["id"]
        if fid not in documents:
            continue
        doc = documents[fid]
        mask = pred_fields(record)
        nativ = native_fields(fid, native, None)
        merged = merge(mask, nativ)
        page_sizes = {page["index"]: (page["widthPt"], page["heightPt"])
                      for page in doc.get("pages", [])}
        for page in (record.get("productionOcr") or {}).get("pages", []):
            page["pageWidthPt"] = page_sizes.get(page["pageIndex"], (595.0, 842.0))[0]
            page["pageHeightPt"] = page_sizes.get(page["pageIndex"], (595.0, 842.0))[1]
        scenarios = {
            "mask_current": mask,
            "mask_guard": relabel(mask, record, "guard",
                                  switch_min=args.switch_min, margin=args.margin),
            "mask_all": relabel(mask, record, "all"),
            "merged_current": merged,
            "merged_guard": relabel(merged, record, "guard",
                                    switch_min=args.switch_min, margin=args.margin),
        }
        form = {"id": fid, "family": doc["form"]["family"],
                "split": doc.get("_split"), "scenarios": {}}
        for name, fields in scenarios.items():
            form["scenarios"][name] = rows_for(doc, fields)
        results.append(form)

    families = defaultdict(list)
    for form in results:
        families[form["family"]].append(form)
    summary = {"forms": results, "families": {}, "scenarios": {},
               "settings": {"switchMin": args.switch_min, "margin": args.margin}}
    for family, forms in sorted(families.items()):
        summary["families"][family] = {
            name: metric.aggregate([form["scenarios"][name] for form in forms])
            for name in forms[0]["scenarios"]}
    for name in results[0]["scenarios"] if results else []:
        summary["scenarios"][name] = metric.aggregate(
            [form["scenarios"][name] for form in results])
    Path(args.out).write_text(json.dumps(summary, indent=1, sort_keys=True) + "\n",
                              encoding="utf-8")
    print(f"forms={len(results)} wrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
