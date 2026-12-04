"""CLI for deterministic OCR text normalization.

Commands::

    python -m recognition_optimizer.textnorm.cli run --run RUN.json \
        [--json OUT.json] [--markdown OUT.md] [--repo-root ROOT]
    python -m recognition_optimizer.textnorm.cli normalize --input IN.json \
        [--out OUT.json] [--field-type text]

``run`` writes aggregate counts only; it never writes document text. The
``normalize`` command is a manual inspection tool and echoes the raw and
normalized text plus every applied rule.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

from ..io import load_run
from .lexicon import Lexicon, load_repo_lexicon, resolve_repo_root
from .rules import ALL_RULE_IDS, normalize_text

_DIGITS = re.compile(r"\d+(?:[.,:/]\d+)*")


def _empty_rule_table() -> dict[str, dict[str, int]]:
    return {
        rule_id: {"changed": 0, "detectionOnly": 0}
        for rule_id in ALL_RULE_IDS
    }


def _record(table: dict[str, dict[str, int]], result: Any) -> None:
    for hit in result.hits:
        entry = table.setdefault(
            hit.rule_id, {"changed": 0, "detectionOnly": 0}
        )
        entry["changed" if hit.changed else "detectionOnly"] += 1


def _digit_sequences(text: str) -> list[str]:
    return _DIGITS.findall(text)


def _has_letter(text: str) -> bool:
    return any(ch.isalpha() for ch in text)


def analyse_run(run_path: str | Path, lexicon: Lexicon) -> dict[str, Any]:
    """Normalize every OCR line and label of one run; return aggregate counts."""
    raw = json.loads(Path(run_path).read_text(encoding="utf-8"))
    run = load_run(run_path)

    ocr_rules = _empty_rule_table()
    label_rules = _empty_rule_table()
    value_rules = _empty_rule_table()

    ocr_changed = 0
    ocr_digit_changes = 0
    for line in run.ocr_lines:
        result = normalize_text(line.text, lexicon=lexicon)
        _record(ocr_rules, result)
        if result.changed:
            ocr_changed += 1
            if _digit_sequences(line.text) != _digit_sequences(result.normalized_text):
                ocr_digit_changes += 1

    label_count = 0
    label_changed = 0
    label_digit_changes = 0
    numeric_like_changed = 0
    for suggestion in run.suggestions:
        claim = suggestion.label_text
        if not claim or not claim.strip():
            continue
        label_count += 1
        result = normalize_text(claim, lexicon=lexicon)
        _record(label_rules, result)
        if result.changed:
            label_changed += 1
            if _digit_sequences(claim) != _digit_sequences(result.normalized_text):
                label_digit_changes += 1
            if not _has_letter(claim):
                numeric_like_changed += 1

    value_checks: list[dict[str, Any]] = []
    for leg, field_type in (
        ("textLeg", "text"),
        ("dateLeg", "date"),
        ("numberLeg", "number"),
    ):
        leg_data = raw.get(leg)
        if not isinstance(leg_data, dict) or not isinstance(
            leg_data.get("value"), str
        ):
            continue
        value = str(leg_data["value"])
        result = normalize_text(value, lexicon=lexicon, field_type=field_type)
        _record(value_rules, result)
        value_checks.append(
            {
                "leg": leg,
                "fieldType": field_type,
                "changed": result.changed,
                "digitSequencesChanged": _digit_sequences(value)
                != _digit_sequences(result.normalized_text),
            }
        )

    return {
        "schemaVersion": 1,
        "kind": "recognition-optimizer-textnorm-run",
        "inputs": {
            "suiteId": run.suite_id,
            "fixtureSha256": str(raw.get("fixtureSha256", "")),
            "engine": str(raw.get("engine", "")),
        },
        "ocrLines": {
            "count": len(run.ocr_lines),
            "changed": ocr_changed,
            "digitSequenceChanges": ocr_digit_changes,
            "rules": ocr_rules,
        },
        "labels": {
            "count": label_count,
            "changed": label_changed,
            "digitSequenceChanges": label_digit_changes,
            "numericLikeChanged": numeric_like_changed,
            "rules": label_rules,
        },
        "values": {
            "checks": value_checks,
            "rules": value_rules,
        },
        "safety": {
            "ocrDigitSequenceChanges": ocr_digit_changes,
            "labelDigitSequenceChanges": label_digit_changes,
            "numericLikeLabelsChanged": numeric_like_changed,
            "valueLegsChanged": sum(1 for check in value_checks if check["changed"]),
            "valueLegDigitChanges": sum(
                1 for check in value_checks if check["digitSequencesChanged"]
            ),
        },
    }


def _rule_rows(rules: dict[str, dict[str, int]]) -> list[str]:
    rows = ["| Rule | changed | detection-only |", "| --- | ---: | ---: |"]
    for rule_id in ALL_RULE_IDS:
        entry = rules.get(rule_id, {"changed": 0, "detectionOnly": 0})
        rows.append(
            f"| `{rule_id}` | {entry['changed']} | {entry['detectionOnly']} |"
        )
    return rows


def run_markdown(report: dict[str, Any], source: str) -> str:
    lines = [
        "# Text normalization — run report",
        "",
        f"- Run: `{source}`",
        f"- Suite: `{report['inputs']['suiteId']}`",
        f"- OCR lines: {report['ocrLines']['count']}, changed "
        f"{report['ocrLines']['changed']}",
        f"- Label claims: {report['labels']['count']}, changed "
        f"{report['labels']['changed']}",
        "",
        "## Safety",
        "",
        "| Check | Value |",
        "| --- | ---: |",
    ]
    for key, value in report["safety"].items():
        lines.append(f"| `{key}` | {value} |")
    lines += ["", "## OCR line rules", ""] + _rule_rows(report["ocrLines"]["rules"])
    lines += ["", "## Label rules", ""] + _rule_rows(report["labels"]["rules"])
    if report["values"]["checks"]:
        lines += ["", "## Value legs", "", "| Leg | Type | changed |", "| --- | --- | ---: |"]
        for check in report["values"]["checks"]:
            lines.append(
                f"| `{check['leg']}` | {check['fieldType']} | {check['changed']} |"
            )
    return "\n".join(lines) + "\n"


def _load_items(path: str) -> list[Any]:
    text = sys.stdin.read() if path == "-" else Path(path).read_text(encoding="utf-8")
    stripped = text.strip()
    if not stripped:
        return []
    if stripped.startswith("[") or stripped.startswith("{"):
        try:
            data = json.loads(stripped)
        except json.JSONDecodeError:
            data = None
        if data is not None:
            if isinstance(data, list):
                return data
            if isinstance(data, dict) and "items" in data:
                return list(data["items"])
            return [data]
    return [json.loads(line) for line in stripped.splitlines() if line.strip()]


def _normalize_item(item: Any, lexicon: Lexicon, field_type: str | None) -> dict[str, Any]:
    if isinstance(item, str):
        text, item_type, next_line = item, field_type, None
    else:
        text = str(item.get("text", ""))
        item_type = item.get("fieldType", field_type)
        next_line = item.get("nextLine")
    result = normalize_text(
        text, lexicon=lexicon, field_type=item_type, next_line=next_line
    )
    return result.to_dict()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="recognition-optimizer-textnorm",
        description="Deterministic OCR text normalization (raw evidence preserved).",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    run_parser = sub.add_parser("run", help="aggregate normalization report for a run")
    run_parser.add_argument("--run", required=True)
    run_parser.add_argument("--json", dest="json_out")
    run_parser.add_argument("--markdown", dest="markdown_out")
    run_parser.add_argument("--repo-root")

    norm_parser = sub.add_parser("normalize", help="normalize text items")
    norm_parser.add_argument("--input", required=True, help="JSON/JSONL file or -")
    norm_parser.add_argument("--out")
    norm_parser.add_argument("--field-type")
    norm_parser.add_argument("--repo-root")

    args = parser.parse_args(argv)
    root = Path(args.repo_root) if args.repo_root else resolve_repo_root(Path(__file__))
    lexicon = load_repo_lexicon(root)

    if args.command == "run":
        report = analyse_run(args.run, lexicon)
        payload = json.dumps(report, indent=1, sort_keys=True) + "\n"
        if args.json_out:
            Path(args.json_out).write_text(payload, encoding="utf-8")
        else:
            sys.stdout.write(payload)
        if args.markdown_out:
            Path(args.markdown_out).write_text(
                run_markdown(report, args.run), encoding="utf-8"
            )
        return 0

    items = _load_items(args.input)
    results = [_normalize_item(item, lexicon, args.field_type) for item in items]
    payload = json.dumps(results, indent=1, sort_keys=True, ensure_ascii=False) + "\n"
    if args.out:
        Path(args.out).write_text(payload, encoding="utf-8")
    else:
        sys.stdout.write(payload)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
