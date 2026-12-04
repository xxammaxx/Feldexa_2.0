#!/usr/bin/env python3
"""Benchmark-B: global assignment on GT boxes and production boxes.

Runs the identical solver on (a) FEX-DE corpus GT field boxes and (b) the
production run's detected boxes, then writes:

* ``<form_id>.assignments.json`` — the deterministic Benchmark-B export;
* ``benchmark-b.json`` — metrics per mode, per page, export validation and
  byte-determinism evidence.

No host paths, timestamps or wall-clock values enter the JSON report.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any

from .cli import _claims_only, run as run_cli
from .evaluate import evaluate
from .export import validate_output
from .sources import candidate_labels_from_gt

_STATUSES = ("assigned", "ambiguous", "unresolved")


def _namespace(**overrides) -> argparse.Namespace:
    values = {
        "pdf": None,
        "gt": None,
        "out": "/tmp/recopt-benchmark-b",
        "reference": None,
        "predictions": None,
        "form_id": None,
        "text_source": "text-layer",
        "fields": "gt",
        "pages": None,
        "export_dir": None,
    }
    values.update(overrides)
    return argparse.Namespace(**values)


def _page_metrics(result: dict[str, Any], candidate_labels: dict[str, list[str]]) -> list[dict[str, Any]]:
    assignments = result["_assignments"]
    gt_fields = result["_gtFields"]
    evaluated = set(result["_evaluatedIds"])
    pages = sorted({field.page_index for field in gt_fields})
    rows: list[dict[str, Any]] = []
    for page in pages:
        field_ids = {field.id for field in gt_fields if field.page_index == page} & evaluated
        if not field_ids:
            continue
        metrics = evaluate(assignments, gt_fields, field_ids=field_ids, candidate_labels=candidate_labels)
        claims = evaluate(
            _claims_only(assignments), gt_fields, field_ids=field_ids, candidate_labels=candidate_labels
        )
        rows.append(
            {
                "pageIndex": page,
                "fields": metrics["fields"],
                "labelAccuracy": metrics["labelAccuracy"],
                "coverage": metrics["coverage"],
                "e2eRecall": metrics["e2eRecall"],
                "f1": metrics["f1"],
                "correct": metrics["correct"],
                "withTruth": metrics["withTruth"],
                "claimAccuracy": claims["labelAccuracy"],
                "claimCoverage": claims["coverage"],
                "textConfirmed": metrics["byVerification"].get("text-confirmed"),
                "ambiguousVerified": metrics["byVerification"].get("ambiguous"),
                "byType": metrics["byType"],
            }
        )
    return rows


def _assignment_summary(result: dict[str, Any]) -> dict[str, Any]:
    metrics = result["metrics"]
    return {
        "assignment": metrics["assignment"],
        "claims": metrics["assignmentClaims"],
        "claimsOfficial": metrics["assignmentClaimsOfficial"],
        "textConfirmed": metrics["assignmentTextConfirmed"],
        "status": metrics["assignmentStatus"],
        "fullyCorrect": metrics["fullyCorrect"],
    }


def _export_bytes(payload: dict[str, Any]) -> bytes:
    return (json.dumps(payload, indent=1, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def run_benchmark(
    *,
    pdf: str,
    gt: str,
    predictions: str,
    form_id: str,
    out_dir: str,
    export_dir: str,
    reference: str | None = None,
) -> dict[str, Any]:
    gt_result = run_cli(
        _namespace(pdf=pdf, gt=gt, predictions=predictions, form_id=form_id, fields="gt", reference=reference)
    )
    production_result = run_cli(
        _namespace(
            pdf=pdf,
            gt=gt,
            predictions=predictions,
            form_id=form_id,
            fields="production",
            reference=reference,
        )
    )
    raw = json.loads(Path(gt).read_text(encoding="utf-8"))
    candidate_labels = candidate_labels_from_gt(raw)

    # A second full solve must reproduce the export byte for byte.
    repeat = run_cli(
        _namespace(
            pdf=pdf,
            gt=gt,
            predictions=predictions,
            form_id=form_id,
            fields="production",
            reference=reference,
        )
    )
    first_bytes = _export_bytes(production_result["benchmarkB"])
    second_bytes = _export_bytes(repeat["benchmarkB"])
    deterministic = first_bytes == second_bytes

    export_path = Path(export_dir)
    export_path.mkdir(parents=True, exist_ok=True)
    export_file = export_path / f"{form_id}.assignments.json"
    export_file.write_bytes(first_bytes)
    if not deterministic:
        raise SystemExit("Benchmark-B export is not byte-deterministic")

    production_ids = {field.id for field in production_result["_fields"]}
    violations = validate_output(production_result["benchmarkB"], production_ids)
    if violations:
        raise SystemExit("Benchmark-B export contract: " + ", ".join(violations[:8]))

    gt_metrics = _assignment_summary(gt_result)
    production_metrics = _assignment_summary(production_result)
    report = {
        "schemaVersion": 1,
        "kind": "rec-opt-assignment-benchmark",
        "formId": form_id,
        "sourceSha256": str(raw.get("form", {}).get("sha256", "")),
        "textSource": "pdf-text-layer",
        "request": {
            "gtBoxes": "FEX-DE corpus GT field boxes",
            "productionBoxes": "production suggestion boxes, GT label truth via IoU>=0.5",
            "export": "<form_id>.assignments.json, Benchmark-B claim contract",
        },
        "gtBoxes": {
            **gt_metrics,
            "productionBaseline": gt_result["metrics"].get("production"),
            "pages": _page_metrics(gt_result, candidate_labels),
        },
        "productionBoxes": {
            **production_metrics,
            "baseline": production_result["metrics"].get("production"),
            "pages": _page_metrics(production_result, candidate_labels),
        },
        "export": {
            "file": export_file.name,
            "sha256": hashlib.sha256(first_bytes).hexdigest(),
            "assignments": len(production_result["benchmarkB"]["assignments"]),
            "status": {
                name: sum(
                    1
                    for item in production_result["benchmarkB"]["assignments"]
                    if item["status"] == name
                )
                for name in _STATUSES
            },
            "violations": violations,
            "repeatSolveByteIdentical": deterministic,
        },
        "config": production_result["assignmentResult"]["config"],
    }
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    (out / "benchmark-b.json").write_text(
        json.dumps(report, indent=1, sort_keys=True, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    (out / "gt-metrics.json").write_text(
        json.dumps(gt_result["metrics"], indent=1, sort_keys=True, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    (out / "production-metrics.json").write_text(
        json.dumps(production_result["metrics"], indent=1, sort_keys=True, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--gt", required=True)
    parser.add_argument("--predictions", required=True)
    parser.add_argument("--form-id", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--export-dir", required=True)
    parser.add_argument("--reference")
    args = parser.parse_args(argv)
    report = run_benchmark(
        pdf=args.pdf,
        gt=args.gt,
        predictions=args.predictions,
        form_id=args.form_id,
        out_dir=args.out,
        export_dir=args.export_dir,
        reference=args.reference,
    )
    print(
        json.dumps(
            {
                "gtBoxes": report["gtBoxes"]["assignment"],
                "productionBoxes": report["productionBoxes"]["assignment"],
                "export": report["export"],
            },
            indent=1,
            sort_keys=True,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
