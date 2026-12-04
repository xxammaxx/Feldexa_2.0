"""CLI for deterministic GT/prediction mismatch diagnostics.

    python -m recognition_optimizer.diagnostics.cli classify \
        --run RUN.json --gt GT.json [--iou 0.5] \
        [--json OUT.json] [--markdown OUT.md] [--repo-root ROOT]

The JSON report carries field and prediction ids, class names, geometry and
aggregate counts; it carries no document text.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

from ..textnorm.lexicon import load_repo_lexicon, resolve_repo_root
from .classify import CLASSES, DiagnosticsReport, classify


def _count_rows(counts: dict[str, int]) -> list[str]:
    rows = ["| Class | Count |", "| --- | ---: |"]
    for name in CLASSES:
        rows.append(f"| `{name}` | {counts.get(name, 0)} |")
    return rows


def report_markdown(report: DiagnosticsReport, run_path: str, gt_path: str) -> str:
    data = report.to_dict()
    mismatches = data["mismatches"]
    effect = data["labelEffect"]
    lines = [
        "# Recognition diagnostics — GT/prediction mismatches",
        "",
        f"- Run: `{run_path}`",
        f"- GT: `{gt_path}`",
        f"- Suite: `{data['inputs']['runSuiteId']}` / GT "
        f"`{data['inputs']['gtSuiteId']}` ({data['inputs']['gtFamily']}, "
        f"{data['inputs']['gtSplit']})",
        f"- Source SHA-256: `{data['inputs']['sourceSha256']}`",
        "",
        "## Matching",
        "",
        "| Metric | Value |",
        "| --- | ---: |",
        f"| GT fields | {data['matching']['gtFields']} |",
        f"| Predictions | {data['matching']['predictions']} |",
        f"| Labeled predictions | {data['matching']['labeledPredictions']} |",
        f"| Matched pairs (IoU >= {data['matching']['iouThreshold']}) | "
        f"{data['matching']['matchedPairs']} |",
        f"| Classified mismatches | {mismatches['total']} |",
        "",
        "## Mismatch classes (primary)",
        "",
    ]
    lines += _count_rows(mismatches["byPrimary"])
    lines += ["", "## Mismatch classes (any co-occurring)", ""]
    lines += _count_rows(mismatches["byClassAny"])
    lines += [
        "",
        "## Label comparison",
        "",
        f"- Claims: {effect['claims']}",
        f"- Exact match (metrics semantics): {effect['rawExact']}",
        f"- Normalized match (metrics semantics): {effect['foldEqual']}",
        f"- Text-normalized match: {effect['textnormEqual']}",
        f"- Fixed by text normalization: {len(effect['fixedIds'])}",
        f"- Broken by text normalization: {len(effect['brokenIds'])}",
        "",
        "## Reference quality",
        "",
        "| Metric | Value |",
        "| --- | ---: |",
    ]
    for key, value in data["referenceQuality"].items():
        lines.append(f"| `{key}` | {value} |")
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="recognition-optimizer-diagnostics",
        description="Classify GT/prediction mismatches with deterministic evidence.",
    )
    sub = parser.add_subparsers(dest="command", required=True)
    classify_parser = sub.add_parser("classify")
    classify_parser.add_argument("--run", required=True)
    classify_parser.add_argument("--gt", required=True)
    classify_parser.add_argument("--iou", type=float, default=0.5)
    classify_parser.add_argument("--json", dest="json_out")
    classify_parser.add_argument("--markdown", dest="markdown_out")
    classify_parser.add_argument("--repo-root")
    args = parser.parse_args(argv)

    root = Path(args.repo_root) if args.repo_root else resolve_repo_root(Path(__file__))
    lexicon = load_repo_lexicon(root)
    report = classify(
        args.run, args.gt, lexicon=lexicon, iou_threshold=args.iou
    )
    data = report.to_dict()
    payload = json.dumps(data, indent=1, sort_keys=True) + "\n"
    if args.json_out:
        Path(args.json_out).write_text(payload, encoding="utf-8")
    else:
        sys.stdout.write(payload)
    if args.markdown_out:
        Path(args.markdown_out).write_text(
            report_markdown(report, args.run, args.gt), encoding="utf-8"
        )
    counts = data["mismatches"]
    sys.stderr.write(
        "diagnostics: "
        + ", ".join(
            f"{name}={count}"
            for name, count in counts["byPrimary"].items()
            if count
        )
        + f" (total {counts['total']})\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
