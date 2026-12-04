"""Command line entry point for the recognition benchmark.

Exit codes: 0 report written, 2 invalid input. No output file is written when
an input is invalid.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence

from .registry import RegistryError, build_registry, load_run_index
from .report import build_report, compare_reference, load_frozen_baseline, write_report
from .runs import InputError
from .variants import ALL_VARIANTS, BenchmarkRunner


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="recognition_optimizer.benchmark.cli",
        description="Deterministic A/B/C/D recognition benchmark")
    parser.add_argument("--gt-manifest", required=True,
                        help="FEX-DE GT artifact manifest JSON")
    parser.add_argument("--gt-root", default=None,
                        help="root of the GT artifact paths (default: manifest directory)")
    parser.add_argument("--run-index", required=True,
                        help="benchmark run index JSON (variant A runs)")
    parser.add_argument("--assignment-dir", default=None,
                        help="directory with <form>.assignments.json (variant B)")
    parser.add_argument("--preprocess-dir", default=None,
                        help="directory with <form>.preprocess.json (variant C)")
    parser.add_argument("--variant", action="append", choices=list(ALL_VARIANTS),
                        help="variant or composition to evaluate (repeatable; default: all)")
    parser.add_argument("--baseline", default=None,
                        help="frozen baseline JSON (default: bundled)")
    parser.add_argument("--reference-metrics", default=None,
                        help="official field_metrics JSON to reproduce")
    parser.add_argument("--reference-form", default="wohngeld-bayern-mietzuschuss",
                        help="form id for --reference-metrics")
    parser.add_argument("--selection-margin", type=float, default=0.0,
                        help="strict improvement margin for variant D selection")
    parser.add_argument("--task", default="REC-OPT-BENCHMARK-CONT",
                        help="task label stored in the report")
    parser.add_argument("--out-json", required=True)
    parser.add_argument("--out-md", required=True)
    parser.add_argument("--allow-missing-runs", action="store_true",
                        help="record absent run files as excluded instead of failing")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    variants = tuple(args.variant) if args.variant else ALL_VARIANTS
    manifest = Path(args.gt_manifest)
    gt_root = Path(args.gt_root) if args.gt_root else manifest.parent
    try:
        registry = build_registry(manifest, gt_root)
        run_index = load_run_index(args.run_index, registry,
                                   allow_missing=args.allow_missing_runs)
        baseline = load_frozen_baseline(args.baseline)
        runner = BenchmarkRunner(
            registry, gt_root, run_index,
            assignment_dir=args.assignment_dir,
            preprocess_dir=args.preprocess_dir,
            selection_margin=args.selection_margin,
        )
        outcome = runner.run(variants)
        reference = None
        if args.reference_metrics:
            reference = compare_reference(outcome["variants"], args.reference_metrics,
                                          args.reference_form)
        report = build_report(registry=registry, outcome=outcome,
                              frozen_baseline=baseline, reference=reference,
                              task=args.task)
        write_report(report, args.out_json, args.out_md)
    except (InputError, RegistryError, ValueError) as error:
        print(f"benchmark: {error}", file=sys.stderr)
        return 2
    print(f"benchmark written: {Path(args.out_json).name}, {Path(args.out_md).name}")
    for name in variants:
        block = report["variants"][name]
        print(f"{name}: {block['status']} formsRun="
              f"{block['aggregate']['formsRun']}/{block['aggregate']['forms']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
