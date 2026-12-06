#!/usr/bin/env python3
"""Run the multiline-label repair pass on one production run.

Usage:
  python -m recognition_optimizer.repair.cli \
    --run <wohngeld-run.json> --pdf <Wohngeldantrag.pdf> \
    --out <repair-audit.json> [--apply-run <repaired-run.json>]

The pass reads only the production run (field boxes and current labels) and the
PDF text layer. It never reads a ground truth or reference file.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

from ..assignment.blocks import build_blocks
from ..assignment.sources import extract_text_layer
from ..schema import Box
from .multiline_labels import RepairField, apply_repairs, repair_multiline_labels


def _fields(run: dict[str, Any]) -> list[RepairField]:
    fields: list[RepairField] = []
    for suggestion in run.get("content", {}).get("suggestions", []):
        rect = suggestion["rect"]
        fields.append(
            RepairField(
                id=str(suggestion["id"]),
                page_index=int(suggestion["pageIndex"]),
                box=Box(
                    float(rect["x"]),
                    float(rect["y"]),
                    float(rect["width"]),
                    float(rect["height"]),
                ),
                field_type=str(suggestion.get("proposedType", "text")),
                label=suggestion.get("labelText"),
            )
        )
    return fields


def run(run_path: str, pdf_path: str, out_path: str, apply_run_path: str | None = None) -> dict[str, Any]:
    run_document = json.loads(Path(run_path).read_text(encoding="utf-8"))
    observations = extract_text_layer(pdf_path)
    blocks = build_blocks(observations)
    blocks_by_page: dict[int, list] = {}
    for item in blocks:
        blocks_by_page.setdefault(item.page_index, []).append(item)
    page_widths = {
        page["index"]: float(page["geometry"]["mediaBox"]["width"])
        for page in run_document.get("content", {}).get("pages", [])
    }
    repairs = repair_multiline_labels(_fields(run_document), blocks_by_page, page_widths)
    payload = {
        "schemaVersion": 1,
        "kind": "multiline-label-repair-audit",
        "sourceRun": Path(run_path).name,
        "sourcePdf": Path(pdf_path).name,
        "fields": len(_fields(run_document)),
        "multilineFields": sum(1 for field in _fields(run_document) if field.field_type == "multiline"),
        "repairs": [repair.as_dict() for repair in repairs],
    }
    Path(out_path).write_text(json.dumps(payload, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    if apply_run_path:
        repaired = apply_repairs(run_document, repairs)
        Path(apply_run_path).write_text(
            json.dumps(repaired, ensure_ascii=False, indent=1) + "\n", encoding="utf-8"
        )
    return payload


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", required=True)
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--apply-run")
    args = parser.parse_args(argv)
    payload = run(args.run, args.pdf, args.out, args.apply_run)
    print(
        f"multiline repair: fields={payload['fields']} "
        f"multiline={payload['multilineFields']} repairs={len(payload['repairs'])}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
