#!/usr/bin/env python3
"""Evaluate global label assignment on one form against FEX-DE corpus GT.

Usage:
  python -m recognition_optimizer.assignment.cli \
    --pdf <form.pdf> --gt <corpus-gt.json> --out <dir> \
    [--reference <extract-reference.json>] \
    [--text-source text-layer|ocr-control --predictions <preds.json> --form-id <id>] \
    [--fields gt|production] [--pages 0,1]

The measured label truth is FEX-DE corpus GT 1.1.0. Production ``labelText`` is
only measured with the identical metric function for comparison.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

from .. import io
from ..schema import GtField, map_type
from .evaluate import evaluate, match_production, production_assignments
from .global_solver import solve_document
from .model import Assignment
from .sources import (
    candidate_labels_from_gt,
    extract_text_layer,
    load_prediction,
    load_reference,
    observations_from_lines,
    ocr_control_observations,
    production_fields,
    structures_from_reference,
)


def _page_filter(values: str | None) -> set[int] | None:
    if not values:
        return None
    return {int(part) for part in values.split(",") if part.strip()}


def _primary_fields(gt_fields: list[GtField], pages: set[int] | None) -> list[GtField]:
    return [field for field in gt_fields if pages is None or field.page_index in pages]


def _observations(args: argparse.Namespace, pages: set[int] | None):
    if args.text_source == "text-layer":
        observations = extract_text_layer(args.pdf)
        source = "pdf-text-layer"
    elif args.text_source == "ocr-control":
        if not args.predictions or not args.form_id:
            raise SystemExit("--text-source ocr-control needs --predictions and --form-id")
        prediction = load_prediction(args.predictions, args.form_id)
        observations = ocr_control_observations(prediction)
        source = "production-ocr-control"
    else:
        raise SystemExit(f"unknown text source {args.text_source!r}")
    if pages is not None:
        observations = [item for item in observations if item.page_index in pages]
    return observations, source


def _copy_with_id(assignment: Assignment, field_id: str) -> Assignment:
    from dataclasses import replace

    return replace(assignment, field_id=field_id)


def run(args: argparse.Namespace) -> dict[str, Any]:
    gt_document = io.load_corpus_gt(args.gt)
    raw_gt = json.loads(Path(args.gt).read_text(encoding="utf-8"))
    candidate_labels = candidate_labels_from_gt(raw_gt)
    pages = _page_filter(args.pages)
    gt_fields = _primary_fields(gt_document.fields, pages)

    observations, text_source = _observations(args, pages)

    structures = None
    if args.reference:
        structures = structures_from_reference(load_reference(args.reference))

    fields = gt_fields
    if args.fields == "production":
        if not args.predictions or not args.form_id:
            raise SystemExit("--fields production needs --predictions and --form-id")
        prediction = load_prediction(args.predictions, args.form_id)
        fields = production_fields(prediction)
        if pages is not None:
            fields = [field for field in fields if field.page_index in pages]
        # Keep GT truth for those suggestion boxes through the IoU matching.
        matched = match_production(gt_fields, prediction["content"]["suggestions"])
        suggestion_to_gt = {
            str(prediction["content"]["suggestions"][suggestion_index]["id"]):
            gt_fields[gt_index].id
            for gt_index, suggestion_index, _score in matched
        }

    result = solve_document(
        gt_document.suite_id,
        text_source,
        fields,
        observations,
        structures,
    )
    assignments = [item for page in result.pages for item in page.assignments]
    evaluated_ids = {field.id for field in (gt_fields if args.fields == "gt" else fields)}
    if args.fields == "production":
        assignments = [
            _copy_with_id(item, suggestion_to_gt[item.field_id])
            for item in assignments
            if item.field_id in suggestion_to_gt
        ]
        evaluated_ids = set(suggestion_to_gt.values())

    metrics: dict[str, Any] = {
        "source": {
            "pdf": str(Path(args.pdf).resolve()),
            "gt": str(Path(args.gt).resolve()),
            "reference": str(Path(args.reference).resolve()) if args.reference else None,
            "textSource": text_source,
            "fields": args.fields,
            "pages": sorted(pages) if pages else "all",
            "observations": len(observations),
        },
        "assignment": evaluate(
            assignments,
            gt_fields,
            field_ids=evaluated_ids,
            candidate_labels=candidate_labels,
            label="assignment",
        ),
        "assignmentTextConfirmed": evaluate(
            assignments,
            gt_fields,
            field_ids=evaluated_ids,
            only_text_confirmed=True,
            candidate_labels=candidate_labels,
            label="assignment-text-confirmed",
        ),
        "assignmentStatus": {
            "assigned": sum(1 for item in assignments if item.status == "assigned"),
            "ambiguous": sum(1 for item in assignments if item.status == "ambiguous"),
            "unresolved": sum(1 for item in assignments if item.status == "unresolved"),
        },
        "types": {
            "checkbox": sum(1 for field in gt_fields if field.field_type == "checkbox"),
            "text": sum(1 for field in gt_fields if field.field_type in ("text", "multiline")),
        },
    }

    if args.predictions and args.form_id:
        prediction = load_prediction(args.predictions, args.form_id)
        suggestions = prediction["content"]["suggestions"]
        matched = match_production(gt_fields, suggestions)
        matched = [
            (gt_index, suggestion_index, score)
            for gt_index, suggestion_index, score in matched
            if pages is None or gt_fields[gt_index].page_index in pages
        ]
        baseline, matched_ids = production_assignments(gt_fields, matched, suggestions)
        metrics["production"] = evaluate(
            baseline,
            gt_fields,
            field_ids=matched_ids,
            candidate_labels=candidate_labels,
            label="production-labelText",
        )
        type_agreement = sum(
            1
            for gt_index, suggestion_index, _score in matched
            if map_type(str(suggestions[suggestion_index].get("proposedType", "text")))
            == gt_fields[gt_index].field_type
        )
        metrics["production"]["matchedFields"] = len(matched)
        metrics["production"]["typeAgreement"] = (
            round(type_agreement / len(matched), 4) if matched else None
        )
        metrics["production"]["suggestions"] = len(suggestions)
        if args.fields == "gt":
            # Same detected boxes, same text source, global assignment instead
            # of per-field labelText: an apples-to-apples comparison.
            detected = production_fields(prediction)
            if pages is not None:
                detected = [field for field in detected if field.page_index in pages]
            detected_result = solve_document(
                gt_document.suite_id, text_source, detected, observations, structures
            )
            suggestion_to_gt = {
                str(suggestions[suggestion_index]["id"]): gt_fields[gt_index].id
                for gt_index, suggestion_index, _score in matched
            }
            detected_assignments = [
                _copy_with_id(item, suggestion_to_gt[item.field_id])
                for page in detected_result.pages
                for item in page.assignments
                if item.field_id in suggestion_to_gt
            ]
            metrics["assignmentOnDetectedBoxes"] = evaluate(
                detected_assignments,
                gt_fields,
                field_ids=set(suggestion_to_gt.values()),
                candidate_labels=candidate_labels,
                label="assignment-on-detected-boxes",
            )

    return {
        "assignmentResult": result.as_dict(),
        "metrics": metrics,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--gt", required=True)
    parser.add_argument("--out", required=True, help="output directory")
    parser.add_argument("--reference")
    parser.add_argument("--predictions")
    parser.add_argument("--form-id")
    parser.add_argument("--text-source", default="text-layer", choices=("text-layer", "ocr-control"))
    parser.add_argument("--fields", default="gt", choices=("gt", "production"))
    parser.add_argument("--pages")
    args = parser.parse_args(argv)

    payload = run(args)
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "assignments.json").write_text(
        json.dumps(payload["assignmentResult"], indent=1, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    (out / "metrics.json").write_text(
        json.dumps(payload["metrics"], indent=1, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(payload["metrics"], indent=1, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
