#!/usr/bin/env python3
"""Build the frozen FEX-DE corpus manifest from the host-local PDFs.

This is the authoring tool that produced ``manifest.json``. It reads the
scout's candidate inventory (kept outside the repository), re-hashes and
re-measures every host-local PDF with ``pdfinfo``, ``pdftotext`` and ``qpdf``,
refuses any
non-default AcroForm value, scans the text layer for personal data, and writes
a deterministic schema-1.1.0 manifest.
The manifest contains no PDF bytes, no document text and no ground-truth
geometry.

Usage:
    python3 tools/corpus/fex-de/build_manifest.py \\
        --candidates /path/to/corpus-candidates.json \\
        --corpus-dir /path/to/run/corpus/fex-de \\
        --output tools/corpus/fex-de/manifest.json \\
        --base-commit <40-hex-commit>

The generated manifest is frozen. Re-run only for a new corpus version; do not
silently rewrite a frozen manifest in place.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fex_de_common import (  # noqa: E402  (path bootstrap for script/test use)
    ALLOWED_VALUE_KINDS,
    SPLITS,
    CalculationProbeError,
    classify_field_value,
    field_calculation_action,
    is_calculate_action,
    is_numeric_zero,
    scan_text_personal_data,
    strip_unicode_prefix,
    text_layer_evidence,
)

SCHEMA_VERSION = "1.1.0"

SPLIT_PURPOSE = {
    "development": (
        "Rule/geometry tuning and error analysis; ground truth may be "
        "inspected for these families."
    ),
    "validation": (
        "Threshold and regression checks without holdout optimisation."
    ),
    "holdout": (
        "Sealed until final evaluation; no rule derivation from these "
        "families."
    ),
}
TERMS = {
    "download": "official public blank form, free of charge",
    "license": "not-stated",
    "legalBasis": (
        "amtliches Werk, § 5 UrhG (assessment only, not legal advice)"
    ),
    "clearance": "pending-owner-confirmation",
}
LIMITATIONS = [
    (
        "Steuer is represented by one municipal copy (Stadt Schwäbisch Hall) "
        "of the official ESt 1 A 2024; BFINV and other official PDF endpoints "
        "were unavailable on 2026-12-03."
    ),
    (
        "Rights clearance by the owner is pending. The § 5 UrhG classification "
        "is an assessment, not legal advice. PDFs remain host-local and are "
        "not committed."
    ),
    (
        "BAföG Formblatt 1 contains an official MUSTER example page with "
        "fictional names (Musterstadt/Mustermann); it contains no real "
        "personal data."
    ),
    (
        "Four forms contain non-empty AcroForm defaults only: calculated "
        "zero sums whose AFSimple_Calculate actions were verified, a form "
        "date placeholder and one checkbox preselection. No filled personal "
        "data is present."
    ),
    (
        "Text-layer personal-data detection is heuristic (structured patterns "
        "plus official-contact/Muster context). It cannot prove the absence "
        "of free-form applicant names; filled AcroForm text values are "
        "rejected independently."
    ),
    (
        "One PDF (Kindergeld KG14) makes qpdf exit with a warning ('input "
        "stream is complete but output may still be valid'); pdfinfo and "
        "mutool read it consistently and the checksum is stable."
    ),
    (
        "No page-by-page visual review of every page was performed. Blank "
        "evidence rests on official download sources, the text layer and "
        "empty/default AcroForm values."
    ),
    (
        "Kindergeld and Elterngeld are counted as separate families (11); the "
        "issue treats them as one family (10 in issue sense)."
    ),
    (
        "The manifest holds metadata only. It contains no ground-truth field "
        "rectangles, and the productive raster/recognition path never "
        "receives reference coordinates."
    ),
]


class BuildError(Exception):
    """The source inventory or host corpus is inconsistent."""


def _run(
    command: list[str], *, accept_warning: bool = False
) -> subprocess.CompletedProcess[str]:
    """Run one host tool, fail-closed unless a qpdf warning is accepted.

    qpdf can exit 3 after a repair while still printing valid JSON (the
    Kindergeld KG14 warning); only the qpdf call opts into that warning mode.
    ``pdftotext`` and ``pdfinfo`` must exit 0 so empty/partial output cannot
    silently weaken the text scan.
    """
    completed = subprocess.run(command, capture_output=True, text=True)
    allowed = (0, 3) if accept_warning else (0,)
    if completed.returncode not in allowed:
        raise BuildError(
            f"{' '.join(command[:3])} failed (exit {completed.returncode}): "
            f"{(completed.stderr or completed.stdout).strip()[:400]}"
        )
    return completed


def _pdfinfo(pdf: Path) -> dict[str, Any]:
    output = _run(["pdfinfo", str(pdf)]).stdout
    pages = re.search(r"^Pages:\s*(\d+)\s*$", output, re.MULTILINE)
    size = re.search(
        r"^Page size:\s*([\d.]+)\s*x\s*([\d.]+)\s*pts", output, re.MULTILINE
    )
    version = re.search(r"^PDF version:\s*([\d.]+)\s*$", output, re.MULTILINE)
    rotation = re.search(r"^Page rot:\s*(\d+)\s*$", output, re.MULTILINE)
    encrypted = re.search(r"^Encrypted:\s*(\w+)\s*$", output, re.MULTILINE)
    if not pages or not size or not version:
        raise BuildError(f"pdfinfo output is incomplete for {pdf}")
    return {
        "pageCount": int(pages.group(1)),
        "widthPt": float(size.group(1)),
        "heightPt": float(size.group(2)),
        "pdfVersion": version.group(1),
        "rotation": int(rotation.group(1)) if rotation else 0,
        "encrypted": encrypted.group(1) == "yes" if encrypted else False,
    }


def _pdf_text(pdf: Path) -> str:
    completed = _run(["pdftotext", "-enc", "UTF-8", "-q", str(pdf), "-"])
    return completed.stdout


def _fields(pdf: Path) -> list[dict[str, Any]]:
    output = _run(
        ["qpdf", "--json", "--json-key=acroform", str(pdf)],
        accept_warning=True,
    ).stdout
    try:
        payload = json.loads(output)
    except json.JSONDecodeError as error:
        raise BuildError(f"qpdf acroform output is not JSON: {error}") from error
    fields = payload.get("acroform", {}).get("fields", [])
    if not isinstance(fields, list):
        raise BuildError("qpdf acroform fields are not a list")
    return fields


def _index_pdfs(corpus_dir: Path) -> dict[str, Path]:
    index: dict[str, Path] = {}
    for pdf in sorted(corpus_dir.rglob("*.pdf")):
        digest = hashlib.sha256(pdf.read_bytes()).hexdigest()
        if digest in index:
            raise BuildError(
                f"duplicate PDF bytes: {index[digest]} and {pdf}"
            )
        index[digest] = pdf
    return index


def _classify_fields(pdf: Path, fields: list[dict[str, Any]]) -> list[str]:
    """Classify field values, verifying numerical zeros against ``/AA /C``."""
    kinds: list[str] = []
    for field in fields:
        verified = False
        if is_numeric_zero(field.get("value")):
            try:
                action = field_calculation_action(pdf, field)
            except CalculationProbeError as error:
                raise BuildError(
                    f"{pdf.name}: cannot inspect the calculation action: {error}"
                ) from error
            verified = action is not None and is_calculate_action(action)
        kind = classify_field_value(
            field, calculated_zero_verified=verified
        )
        if kind:
            kinds.append(kind)
    return kinds


def _entry(
    candidate: dict[str, Any],
    pdf: Path,
    corpus_dir: Path,
) -> dict[str, Any]:
    data = pdf.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != candidate["sha256"]:
        raise BuildError(f"{candidate['id']}: sha256 does not match the PDF")
    info = _pdfinfo(pdf)
    if info["encrypted"]:
        raise BuildError(f"{candidate['id']}: encrypted PDF")
    if info["pageCount"] != candidate["pageCount"]:
        raise BuildError(
            f"{candidate['id']}: page count "
            f"{info['pageCount']} != {candidate['pageCount']}"
        )
    if info["rotation"] not in (0, 90, 180, 270):
        raise BuildError(f"{candidate['id']}: unsupported rotation")
    fields = _fields(pdf)
    kinds = _classify_fields(pdf, fields)
    if "other" in kinds:
        raise BuildError(
            f"{candidate['id']}: non-default AcroForm value present; "
            "refusing a filled form"
        )
    if "unconfirmed-zero" in kinds:
        raise BuildError(
            f"{candidate['id']}: numeric zero without a verified "
            "AFSimple_Calculate action; refusing an unconfirmed blank value"
        )
    if not set(kinds) <= ALLOWED_VALUE_KINDS:
        raise BuildError(f"{candidate['id']}: unexpected filled value kinds")
    value_text = "\n".join(
        line
        for field in fields
        for line in (
            strip_unicode_prefix(field.get("value")),
            strip_unicode_prefix(field.get("defaultvalue")),
        )
    )
    scan = text_layer_evidence(
        scan_text_personal_data(_pdf_text(pdf) + "\n" + value_text)
    )
    if scan["personalDataMatches"]:
        raise BuildError(
            f"{candidate['id']}: text layer contains "
            f"{scan['personalDataMatches']} personal-data match(es) "
            f"({', '.join(scan['personalDataCategories'])}); refusing to freeze"
        )
    field_types = Counter(str(field.get("fieldtype", "/unknown")) for field in fields)
    local_path = pdf.relative_to(corpus_dir).as_posix()
    blank_note = None
    if candidate["id"] == "bafoeg-formblatt-1":
        blank_note = (
            "Page 5 is the official MUSTER example table with fictional "
            "names; no real personal data."
        )
    elif kinds:
        blank_note = (
            "Non-empty AcroForm values are document defaults or calculated "
            "zeros with verified calculation actions, not personal data."
        )
    entry: dict[str, Any] = {
        "id": candidate["id"],
        "family": candidate["family"],
        "title": candidate["title"],
        "publisher": candidate["publisher"],
        "sourcePage": candidate["sourcePage"],
        "downloadUrl": candidate["downloadUrl"],
        "retrievedAt": candidate["retrievedAt"],
        "httpStatus": candidate["httpStatus"],
        "version": candidate["version"],
        "templateLineage": candidate["templateLineage"],
        "split": candidate["split"],
        "localPath": local_path,
        "sha256": digest,
        "sizeBytes": len(data),
        "pageCount": info["pageCount"],
        "pageSize": {
            "widthPt": round(info["widthPt"], 2),
            "heightPt": round(info["heightPt"], 2),
        },
        "rotation": info["rotation"],
        "pdfVersion": info["pdfVersion"],
        "acroForm": {
            "present": bool(fields),
            "fieldCount": len(fields),
            "filledWidgetValues": len(kinds),
            "fieldTypes": dict(sorted(field_types.items())),
        },
        "blankEvidence": {
            "filledWidgetValues": len(kinds),
            "filledValueKinds": sorted(set(kinds)),
            "textLayerPersonalData": scan["personalDataMatches"] > 0,
            "textLayerScan": scan,
        },
        "terms": dict(TERMS),
        "verification": {
            "sha256": True,
            "sizeBytes": True,
            "pageCount": True,
            "blankValues": True,
        },
    }
    if blank_note:
        entry["blankEvidence"]["note"] = blank_note
    if candidate.get("notes"):
        entry["notes"] = candidate["notes"]
    return entry


def build_manifest(
    candidates_path: Path,
    corpus_dir: Path,
    *,
    corpus_version: str,
    base_commit: str,
    frozen_at: str,
    verified_at: str,
) -> dict[str, Any]:
    for tool in ("pdfinfo", "pdftotext", "qpdf"):
        if not shutil.which(tool):
            raise BuildError(f"{tool} is required")
    corpus_dir = corpus_dir.resolve()
    inventory = json.loads(candidates_path.read_text(encoding="utf-8"))
    candidates = inventory["candidates"]
    files = _index_pdfs(corpus_dir)
    entries = []
    for candidate in sorted(candidates, key=lambda item: item["id"]):
        pdf = files.get(candidate["sha256"])
        if pdf is None:
            raise BuildError(
                f"{candidate['id']}: PDF sha256 not found in {corpus_dir}"
            )
        entries.append(_entry(candidate, pdf, corpus_dir))

    family_counts = Counter(entry["family"] for entry in entries)
    split_counts = Counter(entry["split"] for entry in entries)
    splits = {}
    for split in SPLITS:
        split_entries = [entry for entry in entries if entry["split"] == split]
        splits[split] = {
            "purpose": SPLIT_PURPOSE[split],
            "families": sorted({entry["family"] for entry in split_entries}),
            "count": len(split_entries),
            "ids": sorted(entry["id"] for entry in split_entries),
        }

    exclusions = []
    for excluded in inventory.get("excludedCandidates", []):
        exclusions.append(
            {
                "title": excluded["candidate"],
                "reason": excluded["reason"],
                "sha256": excluded["sha256"],
                "pageCount": excluded["pageCount"],
            }
        )

    limitations = list(LIMITATIONS)
    manifest: dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "corpusVersion": corpus_version,
        "kind": "fex-de-reference-corpus-manifest",
        "description": (
            "Frozen metadata for the FEX-DE pilot corpus of official German "
            "blank authority forms. PDFs stay host-local; no ground-truth "
            "geometry and no personal data are stored."
        ),
        "freeze": {
            "frozenAt": frozen_at,
            "verifiedAt": verified_at,
            "baseCommit": base_commit,
            "status": "frozen-pending-rights-clearance",
            "verification": (
                "sha256+size+pages+geometry+blank-values+text-layer+"
                "sample-extraction"
            ),
            "inventory": (
                "FEX-CORPUS-SCOUT 2026-12-03 candidate inventory "
                "(host-local, not committed)"
            ),
        },
        "storage": {
            "kind": "host-local",
            "rootEnv": "FEX_DE_CORPUS_DIR",
            "pdfsInRepository": False,
            "note": (
                "Set FEX_DE_CORPUS_DIR to the host-local corpus root; no PDF "
                "is committed to the repository."
            ),
        },
        "summary": {
            "formCount": len(entries),
            "familyCount": len(family_counts),
            "pageCount": sum(entry["pageCount"] for entry in entries),
            "splitCounts": {
                name: split_counts.get(name, 0) for name in SPLITS
            },
            "familyCounts": dict(sorted(family_counts.items())),
            "verifiedSha256": len(entries),
            "verifiedPageCounts": len(entries),
            "blankFormCount": len(entries),
            "minimumsMet": (
                len(entries) >= 50 and len(family_counts) >= 5
            ),
        },
        "splits": splits,
        "entries": entries,
        "exclusions": {
            "count": len(exclusions),
            "items": sorted(exclusions, key=lambda item: item["sha256"]),
        },
        "rightsNotice": (
            "All forms are official public blank downloads. No explicit "
            "open-data licence was confirmed; § 5 UrhG is an assessment, not "
            "legal advice. Owner clearance is pending and no PDF is committed."
        ),
        "limitations": limitations,
        "noGroundTruth": True,
        "noPersonalData": True,
    }
    return manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidates", required=True, type=Path)
    parser.add_argument(
        "--corpus-dir",
        type=Path,
        default=(
            Path(os.environ["FEX_DE_CORPUS_DIR"])
            if os.environ.get("FEX_DE_CORPUS_DIR")
            else None
        ),
    )
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument(
        "--corpus-version", default="fex-de-0.1-pilot-2026-12-03"
    )
    parser.add_argument("--base-commit", required=True)
    parser.add_argument("--frozen-at", default="2026-12-03")
    parser.add_argument("--verified-at", default="2026-12-03")
    args = parser.parse_args(argv)
    if args.corpus_dir is None:
        parser.error("--corpus-dir or FEX_DE_CORPUS_DIR is required")
    if not re.fullmatch(r"[0-9a-f]{40}", args.base_commit):
        parser.error("--base-commit must be a 40-character lowercase hex SHA")
    try:
        manifest = build_manifest(
            args.candidates,
            args.corpus_dir,
            corpus_version=args.corpus_version,
            base_commit=args.base_commit,
            frozen_at=args.frozen_at,
            verified_at=args.verified_at,
        )
    except (BuildError, OSError, KeyError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(manifest, indent=1, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    summary = manifest["summary"]
    print(
        f"wrote {args.output}: forms={summary['formCount']} "
        f"families={summary['familyCount']} pages={summary['pageCount']} "
        f"splits={summary['splitCounts']}",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
