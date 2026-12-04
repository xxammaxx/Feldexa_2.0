"""Reproducible multi-form run of the field-geometry prototype.

    python -m recognition_optimizer.geometry.suite \
        --corpus-root /host/corpus/fex-de \
        --gt-root /host/gt/2026-12-04-fex-de-gt \
        --out-json reports/.../FEX-DE-GEOMETRY.json

The suite reads host-local PDFs and the independent GT. It never reads a
product prediction as ground truth. The Wohngeld case additionally joins the
existing diagnostics report to split the 258 geometry findings into directions.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any, Sequence

from . import structure
from .cli import KIND, SCHEMA_VERSION, _tool_versions, run_case, classify_predictions

__all__ = ["CASES", "run_suite", "main"]

# Corpus manifest ids and their local PDF paths.
CASES: tuple[tuple[str, str, str], ...] = (
    ("wohngeld-bayern-mietzuschuss", "wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf", "wohngeld/wohngeld-bayern-mietzuschuss.json"),
    ("bafoeg-formblatt-1", "bafoeg/bafoeg-formblatt-1.pdf", "development/bafoeg-formblatt-1.json"),
    ("buergergeld-anlage-uh1", "buergergeld/buergergeld-anlage-uh1.pdf", "development/buergergeld-anlage-uh1.json"),
    ("auslaender-aa-nationales-visum", "auslaender/aa-antrag-nationales-visum.pdf", "holdout/auslaender-aa-nationales-visum.json"),
    ("kindergeld-kg1-antrag", "kindergeld/kindergeld-kg1-antrag.pdf", "holdout/kindergeld-kg1-antrag.json"),
    ("rente-v0100-kontenklaerung", "rente/rente-v0100-kontenklaerung.pdf", "validation/rente-v0100-kontenklaerung.json"),
)


def _totals(forms: Sequence[dict[str, Any]]) -> dict[str, Any]:
    gt = sum(item["gt"]["fields"] for item in forms)
    candidates = sum(item["detection"]["candidates"] for item in forms)
    tp = sum(item["detection"]["strict"]["true_positive"] for item in forms)
    precision = tp / candidates if candidates else 0.0
    recall = tp / gt if gt else 0.0
    f1 = (2 * precision * recall / (precision + recall)) if precision + recall else 0.0
    return {
        "forms": len(forms),
        "gtFields": gt,
        "candidates": candidates,
        "truePositive": tp,
        "precision": round(precision, 4),
        "recall": round(recall, 4),
        "f1": round(f1, 4),
    }


def _target_summary(wohngeld: dict[str, Any]) -> dict[str, Any]:
    detection = wohngeld["detection"]
    diagnostics = wohngeld.get("diagnostics", {})
    missing = diagnostics.get("missingGtAll") or detection.get("unmatchedGt", [])
    missing_counts: dict[str, int] = {}
    for row in missing:
        missing_counts[row["cause"]] = missing_counts.get(row["cause"], 0) + 1
    geometry_counts = diagnostics.get("counts", {})
    return {
        "formId": wohngeld["formId"],
        "missingGtFields": len(missing),
        "missingByCause": dict(sorted(missing_counts.items(), key=lambda kv: (-kv[1], kv[0]))),
        "geometryFindings": sum(geometry_counts.values()),
        "geometryByDirection": dict(sorted(geometry_counts.items(), key=lambda kv: (-kv[1], kv[0]))),
    }


def run_suite(
    corpus_root: Path,
    gt_root: Path,
    dpi: float = 200.0,
    render_root: Path | None = None,
    diagnostics_path: Path | None = None,
    predictions_path: Path | None = None,
) -> dict[str, Any]:
    forms: list[dict[str, Any]] = []
    for form_id, pdf_relative, gt_relative in CASES:
        pdf = corpus_root / pdf_relative
        gt = gt_root / gt_relative
        if not pdf.exists() or not gt.exists():
            continue
        render_dir = (render_root / form_id) if render_root else None
        case_diagnostics = diagnostics_path if form_id == "wohngeld-bayern-mietzuschuss" else None
        case_predictions = predictions_path if form_id == "wohngeld-bayern-mietzuschuss" else None
        if case_diagnostics is not None and not case_diagnostics.exists():
            case_diagnostics = None
        if case_predictions is not None and not case_predictions.exists():
            case_predictions = None
        result = run_case(
            pdf,
            gt,
            form_id,
            dpi=dpi,
            render_dir=render_dir,
            diagnostics_path=case_diagnostics,
            predictions_path=case_predictions,
        )
        forms.append(result)
    wohngeld = next((item for item in forms if item["formId"] == "wohngeld-bayern-mietzuschuss"), None)
    report: dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "kind": KIND,
        "dpi": dpi,
        "tools": _tool_versions(),
        "forms": forms,
        "totals": _totals(forms),
    }
    if wohngeld is not None:
        report["target"] = _target_summary(wohngeld)
    return report


def _markdown(report: dict[str, Any]) -> str:
    lines = [
        "# REC-OPT-GEOMETRY measured prototype run",
        "",
        f"DPI: {report['dpi']}. Matching: strict IoU >= 0.5, one-to-one, kind-compatible.",
        "",
        "| Form | GT fields | Candidates | TP | P | R | F1 |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for form in report["forms"]:
        strict = form["detection"]["strict"]
        lines.append(
            f"| {form['formId']} | {form['gt']['fields']} | {form['detection']['candidates']} | "
            f"{strict['true_positive']} | {strict['precision']:.3f} | {strict['recall']:.3f} | {strict['f1']:.3f} |"
        )
    totals = report["totals"]
    lines.append(
        f"| **total** | {totals['gtFields']} | {totals['candidates']} | {totals['truePositive']} | "
        f"{totals['precision']:.3f} | {totals['recall']:.3f} | {totals['f1']:.3f} |"
    )
    return "\n".join(lines) + "\n"


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--corpus-root", type=Path, required=True)
    parser.add_argument("--gt-root", type=Path, required=True)
    parser.add_argument("--dpi", type=float, default=200.0)
    parser.add_argument("--render-root", type=Path)
    parser.add_argument("--diagnostics", type=Path)
    parser.add_argument("--predictions", type=Path)
    parser.add_argument("--out-json", type=Path, required=True)
    parser.add_argument("--out-md", type=Path)
    args = parser.parse_args(argv)
    report = run_suite(
        args.corpus_root,
        args.gt_root,
        dpi=args.dpi,
        render_root=args.render_root,
        diagnostics_path=args.diagnostics,
        predictions_path=args.predictions,
    )
    args.out_json.parent.mkdir(parents=True, exist_ok=True)
    args.out_json.write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    if args.out_md:
        args.out_md.parent.mkdir(parents=True, exist_ok=True)
        args.out_md.write_text(_markdown(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
