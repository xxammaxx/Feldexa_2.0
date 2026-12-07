#!/usr/bin/env python3
"""Native AcroForm path measurement for the FEX-DE cross-form corpus.

The production analysis request carries `nativePdfFields` (page display-space
rectangles) and the detector appends a native rectangle unless a detected
candidate already overlaps it (IoU >= 0.5). Production currently supplies an
empty list: `DocumentAnalysisPage.fromGeometry` has no native argument. This
script extracts the native widget rectangles directly from each corpus PDF's
AcroForm and measures three prediction sets against the frozen GT:

  * mask-only: the retained production suggestions;
  * native-only: AcroForm widget rectangles (no labels, no vector, no text);
  * merged: native + mask under the current detector rule (mask wins) and under
    the opposite tie-break (native wins).

Only the native widget geometry and field type are used. The extractor's label,
text-layer and vector outputs are discarded. The GT is read only to score the
fixed predictions.

Native-only detection is a structural ceiling, not an independent accuracy
claim: the cross-form GT is itself built from AcroForm widget rectangles, so
native-only reproduces the GT geometry by construction. The independent
quantity is the size of the production gap and the merged effect.

Usage (from the repo root):
  python3 reports/fex-de/xform-geometry-2026-12-07/native_scan.py \
    --gt-root /path/to/crossform-gt-2026-12-07 \
    --dev-run reports/fex-de/corpus/run-20261206-crossform-fix-on \
    --validation-run reports/fex-de/corpus/run-20261207-crossform-gt-validation \
    --corpus-root /path/to/corpus/fex-de \
    --extractor tools/corpus/fex-de/extract_ground_truth.py \
    --out reports/fex-de/xform-geometry-2026-12-07/native.json
"""
from __future__ import annotations

import argparse
import collections
import importlib.util
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import analyze as core  # noqa: E402


def load_extractor(path):
    spec = importlib.util.spec_from_file_location("fex_gt_extractor", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def native_widgets(extractor, pdf):
    pages_payload = extractor._qpdf_json(pdf, "pages")
    geometries = [extractor.page_geometry(pdf, page["object"])
                  for page in pages_payload["pages"]]
    fields_payload = extractor.acroform_fields(pdf)
    accepted, excluded = [], []
    for field in fields_payload:
        object_ref = str(field.get("annotation", {}).get("object", ""))
        if not object_ref:
            continue
        raw = extractor._qpdf_object(pdf, object_ref)
        rect_raw = extractor._parse_rect(raw)
        page_index = field.get("pageposfrom1")
        page_index = int(page_index) - 1 if page_index else None
        action = extractor._action_kind(raw)
        calculation = extractor._has_calculation(raw)
        field_type, kind = extractor.classify_field(field, action=action)
        geometry = (geometries[page_index]
                    if page_index is not None and 0 <= page_index < len(geometries)
                    else None)
        display = (extractor.display_rect(
            rect_raw, rotation=geometry["rotation"],
            crop_box=tuple(geometry["cropBox"]))
            if rect_raw is not None and geometry is not None else None)
        rect_value = extractor._rect_dict(*display) if display else None
        flags = field.get("annotation", {}).get("annotationflags")
        flags = int(flags) if flags is not None else None
        reason = None
        if flags is not None and flags & 0x02:
            reason = "hidden"
        elif flags is not None and flags & 0x01:
            reason = "hidden"
        elif flags is not None and flags & 0x20:
            reason = "screen-only"
        elif kind == "pushbutton" or action in ("reset", "submit"):
            reason = "pushbutton"
        elif calculation:
            reason = "calculation-helper"
        elif rect_value is None or rect_value["widthPt"] < 0.5 or rect_value["heightPt"] < 0.5:
            reason = "zero-size"
        elif display is not None and geometry is not None and not extractor._within_page(display, geometry):
            reason = "out-of-page"
        if reason:
            excluded.append(reason)
            continue
        accepted.append(dict(
            page=page_index,
            box=(rect_value["xPt"], rect_value["yPt"],
                 rect_value["widthPt"], rect_value["heightPt"]),
            type=core.TYPE_NORMALIZE.get(field_type, field_type),
            field_type=field_type,
            field_flags=field.get("fieldflags"),
        ))
    return accepted, excluded


def native_predictions(widgets, raw_type=False):
    out = []
    for index, widget in enumerate(widgets):
        if raw_type:
            box = widget["box"]
            short, long = min(box[2], box[3]), max(box[2], box[3])
            is_checkbox = 4 <= short and long <= 20 and (
                long / short if short else 99) <= 1.35
            kind = "checkbox" if is_checkbox else "text"
        else:
            kind = widget["type"]
        out.append(dict(id=f"native-{index}", page=widget["page"], box=widget["box"],
                        type=kind, label=None, cues=(), native=True))
    return out


def merge_mask_wins(item, native):
    """Detector rule: a native rectangle is dropped on mask IoU >= 0.5."""
    kept = [pred for pred in native
            if not any(q["page"] == pred["page"]
                       and core.iou(pred["box"], q["box"]) >= 0.5
                       for q in item["preds"])]
    return item["preds"] + kept


def merge_native_wins(item, native):
    """Opposite tie-break: the direct-structure native rectangle wins."""
    kept = [pred for pred in item["preds"]
            if not any(q["page"] == pred["page"]
                       and core.iou(pred["box"], q["box"]) >= 0.5
                       for q in native)]
    return native + kept


def score(data):
    return core.metrics_for(data)


def mechanism_counts(data, native_by_form):
    counts = collections.defaultdict(collections.Counter)
    for form, item in data.items():
        native = native_by_form[form]
        matched_pred = {pi for _, pi, _ in item["pairs"]}
        for pred in native:
            overlaps = [(index, q) for index, q in enumerate(item["preds"])
                        if q["page"] == pred["page"]
                        and core.iou(pred["box"], q["box"]) >= 0.5]
            if not overlaps:
                counts[item["family"]]["nativeAddedNoMaskOverlap"] += 1
            elif any(index in matched_pred for index, _ in overlaps):
                counts[item["family"]]["nativeDuplicateOfMaskTruePositive"] += 1
            else:
                counts[item["family"]]["nativeOverlapsMaskFalsePositive"] += 1
    return {family: dict(counts[family]) for family in core.FAMILIES}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--dev-run", required=True)
    parser.add_argument("--validation-run", required=True)
    parser.add_argument("--corpus-root", required=True)
    parser.add_argument("--extractor", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    extractor = load_extractor(args.extractor)
    data = core.load_dataset(args.gt_root, args.dev_run, args.validation_run)
    native_by_form = {}
    per_form = {}
    for form in sorted(data):
        item = data[form]
        relative = item["gt"]["source"]["sourceBinding"]["sourcePdfLocalPath"]
        pdf = Path(args.corpus_root, relative)
        if not pdf.exists():
            raise SystemExit(f"missing PDF for {form}: {pdf}")
        widgets, excluded = native_widgets(extractor, pdf)
        gt_count = len(item["fields"])
        if len(widgets) != gt_count:
            raise SystemExit(
                f"{form}: native widgets={len(widgets)} but GT fields={gt_count}")
        native_by_form[form] = native_predictions(widgets)
        per_form[form] = dict(
            family=item["family"], split=item["split"],
            nativeWidgets=len(widgets), excludedWidgets=len(excluded),
            excludedReasons=dict(collections.Counter(excluded)),
            gtFields=gt_count,
        )

    mask = dict(data)
    native_only = {
        form: dict(item, preds=native_by_form[form],
                   pairs=core.match(item["fields"], native_by_form[form]))
        for form, item in data.items()
    }
    native_raw = {
        form: dict(item, preds=native_predictions(native_by_form[form], raw_type=True),
                   pairs=core.match(item["fields"],
                                    native_predictions(native_by_form[form], raw_type=True)))
        for form, item in data.items()
    }
    merged_current = {
        form: dict(item, preds=merge_mask_wins(item, native_by_form[form]),
                   pairs=core.match(item["fields"],
                                    merge_mask_wins(item, native_by_form[form])))
        for form, item in data.items()
    }
    merged_wins = {
        form: dict(item, preds=merge_native_wins(item, native_by_form[form]),
                   pairs=core.match(item["fields"],
                                    merge_native_wins(item, native_by_form[form])))
        for form, item in data.items()
    }
    improved_mask = core.apply_transform(data, scale_checkbox=1.2, split_gated=True,
                                         drop_signature=True, filter_text_label=True)
    merged_wins_improved = {
        form: dict(item, preds=merge_native_wins(item, native_by_form[form]),
                   pairs=core.match(item["fields"],
                                    merge_native_wins(item, native_by_form[form])))
        for form, item in improved_mask.items()
    }
    # Raw AcroForm type is not carried by the current DisplayRect API; measure
    # the same-type lower bound when only the rectangle is available.
    native_raw_types = {form: native_predictions(native_by_form[form], raw_type=True)
                        for form in data}
    merged_wins_raw_type = {}
    for form, item in improved_mask.items():
        preds = merge_native_wins(item, native_raw_types[form])
        merged_wins_raw_type[form] = dict(item, preds=preds,
                                          pairs=core.match(item["fields"], preds))

    output = dict(
        schemaVersion=1,
        kind="fex-de-crossform-native-path-measurement",
        task="xform-geometry",
        note=("Native-only geometry is a structural ceiling: the GT is built from "
              "the same AcroForm widgets. GT is used only after the prediction "
              "set is fixed; no GT label or text-layer content enters recognition."),
        inputs=dict(gtRoot=str(args.gt_root), devRun=str(args.dev_run),
                    validationRun=str(args.validation_run),
                    corpusRoot=str(args.corpus_root), extractor=str(args.extractor)),
        totals=dict(
            forms=len(data), nativeWidgets=sum(v["nativeWidgets"] for v in per_form.values()),
            excludedWidgets=sum(v["excludedWidgets"] for v in per_form.values()),
            gtFields=sum(v["gtFields"] for v in per_form.values()),
        ),
        perForm=per_form,
        mechanism=mechanism_counts(data, native_by_form),
        maskOnly=score(mask),
        maskImproved=score(improved_mask),
        nativeOnlyAcroFormType=score(native_only),
        nativeOnlyRectInferredType=score(native_raw),
        mergedCurrentMaskWins=score(merged_current),
        mergedNativeWins=score(merged_wins),
        mergedNativeWinsImprovedMask=score(merged_wins_improved),
        mergedNativeWinsImprovedMaskRectInferredType=score(merged_wins_raw_type),
    )
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(output, ensure_ascii=False, indent=1,
                                         sort_keys=True) + "\n", encoding="utf-8")
    print(f"wrote {args.out}: forms={len(data)} widgets={output['totals']['nativeWidgets']} "
          f"mask={output['maskOnly']['ALL']['f1']:.4f} "
          f"merged={output['mergedNativeWinsImprovedMask']['ALL']['f1']:.4f}")


if __name__ == "__main__":
    main()
