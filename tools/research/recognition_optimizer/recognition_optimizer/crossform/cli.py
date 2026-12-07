"""CLI for the deterministic cross-form optimization harness.

Exit codes: 0 success, 1 regression or validation mismatch, 2 invalid input.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence

from .dataset import CrossformError, discover_predictions, load_dataset
from .evaluate import (
    DEFAULT_REGRESSION_METRICS, build_baseline, compare_evaluation, evaluate,
    load_baseline, write_json,
)
from .report import (
    render_comparison_md, render_evaluation_md, render_validation_md,
)
from .validate import validate_against_reference


def _common(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--gt-root", required=True,
                        help="cross-form GT artifact root (manifest.json)")
    parser.add_argument("--predictions", action="append", required=True,
                        help="run directory, directory of <id>.json or index JSON "
                             "(repeatable)")
    parser.add_argument("--out-json", required=True)
    parser.add_argument("--out-md", default=None)
    parser.add_argument("--title", default="Cross-form evaluation")


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="recognition_optimizer.crossform.cli",
        description="Deterministic cross-form recognition evaluation")
    sub = parser.add_subparsers(dest="command", required=True)

    evaluate_parser = sub.add_parser("evaluate", help="score a predictions set")
    _common(evaluate_parser)
    evaluate_parser.add_argument("--allow-missing", action="store_true")

    freeze_parser = sub.add_parser("freeze", help="freeze an evaluation as baseline")
    _common(freeze_parser)
    freeze_parser.add_argument("--baseline-id", required=True)
    freeze_parser.add_argument("--base-commit", default=None)
    freeze_parser.add_argument("--note", action="append", default=[])

    compare_parser = sub.add_parser("compare", help="compare candidate vs baseline")
    _common(compare_parser)
    compare_parser.add_argument("--baseline", required=True,
                                help="frozen baseline JSON")
    compare_parser.add_argument("--tolerance", type=float, default=0.0,
                                help="allowed rate decrease before a regression")
    compare_parser.add_argument("--tracked-metric", action="append", default=None,
                                help="metric name (repeatable; default: regression set)")
    compare_parser.add_argument("--allow-dataset-change", action="store_true",
                                help="report a changed GT hash as a warning")

    validate_parser = sub.add_parser("validate", help="validate against official metrics")
    _common(validate_parser)
    validate_parser.add_argument("--reference-metrics", default=None,
                                 help="directory with <id>.metrics.json")
    validate_parser.add_argument("--reference-summary", default=None,
                                 help="official metrics-summary.json")
    return parser


def _write_markdown(path: str | None, text: str) -> None:
    if not path:
        return
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text, encoding="utf-8")


def _evaluate(args: argparse.Namespace, *, allow_missing: bool,
              allow_extra: bool) -> dict:
    dataset = load_dataset(args.gt_root)
    predictions = discover_predictions(args.predictions)
    return evaluate(dataset, predictions, allow_missing=allow_missing,
                    allow_extra=allow_extra)


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        if args.command == "evaluate":
            evaluation = _evaluate(args, allow_missing=args.allow_missing,
                                   allow_extra=True)
            write_json(args.out_json, evaluation)
            _write_markdown(args.out_md,
                            render_evaluation_md(evaluation, title=args.title))
            dataset = evaluation["dataset"]
            print(f"evaluated {dataset['gtForms']} forms: "
                  f"{evaluation['all']['gtFields']} fields, "
                  f"{evaluation['all']['matched']} matched")
            return 0

        if args.command == "freeze":
            evaluation = _evaluate(args, allow_missing=False, allow_extra=True)
            baseline = build_baseline(
                evaluation, baseline_id=args.baseline_id,
                base_commit=args.base_commit, notes=args.note)
            write_json(args.out_json, baseline)
            _write_markdown(args.out_md,
                            render_evaluation_md(baseline, title=args.title))
            print(f"frozen baseline {args.baseline_id}: "
                  f"{baseline['dataset']['gtForms']} forms, "
                  f"fingerprint {baseline['dataset']['fingerprint']}")
            return 0

        if args.command == "compare":
            baseline = load_baseline(args.baseline)
            candidate = _evaluate(args, allow_missing=True, allow_extra=True)
            tracked = tuple(args.tracked_metric) if args.tracked_metric \
                else DEFAULT_REGRESSION_METRICS
            comparison = compare_evaluation(
                baseline, candidate, tolerance=args.tolerance,
                tracked_metrics=tracked,
                allow_dataset_change=args.allow_dataset_change)
            write_json(args.out_json, comparison)
            _write_markdown(args.out_md,
                            render_comparison_md(comparison, title=args.title))
            summary = comparison["summary"]
            print(f"{comparison['status']}: regressions={summary['regressions']} "
                  f"improvements={summary['improvements']} "
                  f"missing={summary['missingForms']}")
            return 0 if comparison["status"] == "PASS" else 1

        if args.command == "validate":
            if not args.reference_metrics and not args.reference_summary:
                raise ValueError(
                    "--reference-metrics or --reference-summary is required")
            evaluation = _evaluate(args, allow_missing=False, allow_extra=True)
            validation = validate_against_reference(
                evaluation, reference_metrics_dir=args.reference_metrics,
                reference_summary=args.reference_summary)
            write_json(args.out_json, validation)
            _write_markdown(args.out_md,
                            render_validation_md(validation, title=args.title))
            print(f"{validation['status']}: "
                  f"{len(validation['mismatches'])} mismatches, "
                  f"{validation['checked']['values']} values checked")
            return 0 if validation["status"] == "PASS" else 1
    except (CrossformError, ValueError, KeyError, TypeError) as error:
        print(f"crossform: {error}", file=sys.stderr)
        return 2
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
