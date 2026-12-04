#!/usr/bin/env python3
"""Select FEX-DE corpus forms, verify host-local bytes, emit the staged manifest.

The frozen corpus manifest (``manifest.json``) records metadata only; the PDFs
stay host-local. This helper is the host-side half of the cross-form emulator
harness:

* select entries by development/validation/holdout split, family and/or id;
* resolve every ``localPath`` inside the corpus root (no absolute path, no
  ``..`` escape, no symlink escape);
* re-derive SHA-256, byte size and page count (poppler ``pdfinfo``) from the
  file bytes and reject any drift;
* emit the staged manifest the Android integration test reads from the device.

It never copies or modifies a PDF. It fails closed: an unknown split, family or
form id, an empty selection, a missing file, or any hash/size/page mismatch is
an error rather than a skipped form.

Usage:
    python3 tools/corpus/fex-de/select_corpus.py \
        --corpus-root /path/to/corpus \
        --split validation \
        --output /tmp/fex-corpus-staged.json

Exit codes:
    0  selection verified
    1  selection or verification failure
    2  usage error or a required host tool is unavailable
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any, Iterable, Sequence

SPLITS = ("development", "validation", "holdout")
DEFAULT_MANIFEST = Path(__file__).with_name("manifest.json")
DEFAULT_DEVICE_DIR = "/data/local/tmp/fex-corpus-fixtures"
STAGED_SCHEMA_VERSION = 1
_REQUIRED_ENTRY_KEYS = (
    "id",
    "family",
    "split",
    "localPath",
    "sha256",
    "sizeBytes",
    "pageCount",
    "title",
)
_ID_PATTERN = re.compile(r"^[a-z0-9][a-z0-9-]*$")
_SHA256_PATTERN = re.compile(r"^[0-9a-f]{64}$")
_DEVICE_DIR_COMPONENT = re.compile(r"^[A-Za-z0-9._-]+$")
_DIGEST_CHUNK = 1024 * 1024


class SelectionError(Exception):
    """The selection or one host-local corpus file violates a contract."""


class ToolUnavailable(Exception):
    """A required host verification tool is missing."""


def load_manifest(path: Path) -> dict[str, Any]:
    """Read the frozen corpus manifest and validate its entry structure."""
    try:
        manifest = json.loads(Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise SelectionError(f"manifest not found: {path}") from exc
    except json.JSONDecodeError as exc:
        raise SelectionError(f"manifest is not valid JSON: {path}: {exc}") from exc
    if not isinstance(manifest, dict):
        raise SelectionError("manifest root must be a JSON object")
    entries = manifest.get("entries")
    if not isinstance(entries, list) or not entries:
        raise SelectionError("manifest carries no entries")
    seen_ids: set[str] = set()
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise SelectionError(f"entry {index} is not a JSON object")
        missing = [key for key in _REQUIRED_ENTRY_KEYS if key not in entry]
        if missing:
            raise SelectionError(
                f"entry {index} misses required keys {missing}"
            )
        entry_id = entry["id"]
        if not isinstance(entry_id, str) or not _ID_PATTERN.fullmatch(entry_id):
            raise SelectionError(f"entry {index} has an unsafe id: {entry_id!r}")
        if entry_id in seen_ids:
            raise SelectionError(f"duplicate entry id: {entry_id}")
        seen_ids.add(entry_id)
        if entry["split"] not in SPLITS:
            raise SelectionError(
                f"entry {entry_id} has unknown split {entry['split']!r}"
            )
        if not isinstance(entry["sha256"], str) or not _SHA256_PATTERN.fullmatch(
            entry["sha256"]
        ):
            raise SelectionError(f"entry {entry_id} has an invalid sha256")
        for key in ("sizeBytes", "pageCount"):
            if not isinstance(entry[key], int) or isinstance(entry[key], bool):
                raise SelectionError(f"entry {entry_id} has a non-integer {key}")
            if entry[key] <= 0:
                raise SelectionError(f"entry {entry_id} has a non-positive {key}")
        if not isinstance(entry["localPath"], str) or not entry["localPath"]:
            raise SelectionError(f"entry {entry_id} has an empty localPath")
    return manifest


def manifest_families(manifest: dict[str, Any]) -> set[str]:
    """Return the families the manifest actually contains."""
    return {entry["family"] for entry in manifest["entries"]}


def select_entries(
    manifest: dict[str, Any],
    *,
    splits: Iterable[str] = (),
    families: Iterable[str] = (),
    ids: Iterable[str] = (),
) -> list[dict[str, Any]]:
    """Select entries by split/family/id in manifest order.

    Empty filters match everything. Unknown filter values are errors; a filter
    that matches no entry is an error. Selection is deterministic because the
    manifest order is preserved.
    """
    split_filter = tuple(dict.fromkeys(splits))
    family_filter = tuple(dict.fromkeys(families))
    id_filter = tuple(dict.fromkeys(ids))

    unknown_splits = [value for value in split_filter if value not in SPLITS]
    if unknown_splits:
        raise SelectionError(f"unknown split(s): {unknown_splits}")
    known_families = manifest_families(manifest)
    unknown_families = [
        value for value in family_filter if value not in known_families
    ]
    if unknown_families:
        raise SelectionError(f"unknown family/families: {unknown_families}")
    known_ids = {entry["id"] for entry in manifest["entries"]}
    unknown_ids = [value for value in id_filter if value not in known_ids]
    if unknown_ids:
        raise SelectionError(f"unknown form id(s): {unknown_ids}")

    selected = [
        entry
        for entry in manifest["entries"]
        if (not split_filter or entry["split"] in split_filter)
        and (not family_filter or entry["family"] in family_filter)
        and (not id_filter or entry["id"] in id_filter)
    ]
    if not selected:
        raise SelectionError("selection matches no corpus form")
    return selected


def resolve_local_path(corpus_root: Path, entry: dict[str, Any]) -> Path:
    """Resolve one entry's localPath inside the corpus root, or fail closed."""
    local = entry["localPath"]
    if Path(local).is_absolute() or local.startswith("/"):
        raise SelectionError(
            f"entry {entry['id']} has an absolute localPath: {local!r}"
        )
    if ".." in Path(local).parts:
        raise SelectionError(
            f"entry {entry['id']} has a parent-directory escape: {local!r}"
        )
    root = Path(corpus_root).resolve()
    resolved = (root / local).resolve()
    if not resolved.is_relative_to(root):
        raise SelectionError(
            f"entry {entry['id']} resolves outside the corpus root"
        )
    return resolved


def sha256_file(path: Path) -> str:
    """Hash a file in bounded chunks."""
    digest = hashlib.sha256()
    with Path(path).open("rb") as handle:
        while True:
            chunk = handle.read(_DIGEST_CHUNK)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def pdf_page_count(path: Path, *, pdfinfo: str = "pdfinfo") -> int:
    """Return the page count from poppler ``pdfinfo``, or fail closed."""
    try:
        completed = subprocess.run(
            [pdfinfo, str(path)], capture_output=True, text=True
        )
    except FileNotFoundError as exc:
        raise ToolUnavailable(f"pdfinfo not found: {pdfinfo}") from exc
    if completed.returncode != 0:
        detail = (completed.stderr or "").strip()[:200]
        raise SelectionError(
            f"pdfinfo failed for {Path(path).name} (exit "
            f"{completed.returncode}): {detail}"
        )
    match = re.search(r"^Pages:\s+(\d+)\s*$", completed.stdout, re.MULTILINE)
    if not match:
        raise SelectionError(
            f"pdfinfo reported no page count for {Path(path).name}"
        )
    return int(match.group(1))


def verify_entries(
    corpus_root: Path,
    entries: Sequence[dict[str, Any]],
    *,
    check_page_count: bool = True,
    pdfinfo: str = "pdfinfo",
) -> list[dict[str, Any]]:
    """Verify every selected file and return its staged-manifest form record.

    All mismatches are collected first so one run reports every drift instead
    of only the first. No record is returned unless every file verified.
    """
    problems: list[str] = []
    verified: list[dict[str, Any]] = []
    used_paths: set[Path] = set()
    for entry in entries:
        entry_id = entry["id"]
        try:
            path = resolve_local_path(corpus_root, entry)
        except SelectionError as exc:
            problems.append(str(exc))
            continue
        if path in used_paths:
            problems.append(f"{entry_id}: localPath is used twice: {path}")
            continue
        used_paths.add(path)
        if not path.is_file():
            problems.append(f"{entry_id}: missing host file {path}")
            continue
        actual_size = path.stat().st_size
        if actual_size != entry["sizeBytes"]:
            problems.append(
                f"{entry_id}: size {actual_size} != manifest {entry['sizeBytes']}"
            )
        actual_sha = sha256_file(path)
        if actual_sha != entry["sha256"]:
            problems.append(
                f"{entry_id}: sha256 {actual_sha} != manifest {entry['sha256']}"
            )
        if check_page_count:
            try:
                actual_pages = pdf_page_count(path, pdfinfo=pdfinfo)
            except SelectionError as exc:
                problems.append(f"{entry_id}: {exc}")
            else:
                if actual_pages != entry["pageCount"]:
                    problems.append(
                        f"{entry_id}: pageCount {actual_pages} != manifest "
                        f"{entry['pageCount']}"
                    )
        verified.append(
            {
                "id": entry_id,
                "family": entry["family"],
                "split": entry["split"],
                "displayName": Path(entry["localPath"]).name,
                "sha256": entry["sha256"],
                "sizeBytes": entry["sizeBytes"],
                "pageCount": entry["pageCount"],
                "localPath": entry["localPath"],
            }
        )
    if problems:
        detail = "\n  - ".join(problems)
        raise SelectionError(f"corpus verification failed:\n  - {detail}")
    return verified


def normalize_device_dir(device_dir: str) -> str:
    """Normalize one absolute device path, or fail closed.

    The driver clears this directory with ``rm -rf`` as the shell user, so a
    ``..``, ``.`` or empty component is rejected instead of normalized away.
    """
    if not isinstance(device_dir, str) or not device_dir:
        raise SelectionError("device directory must be a non-empty string")
    if not device_dir.startswith("/"):
        raise SelectionError(
            f"device directory must be an absolute path: {device_dir!r}"
        )
    trimmed = device_dir.rstrip("/")
    if not trimmed:
        raise SelectionError("device directory must not be the root directory")
    for component in trimmed[1:].split("/"):
        if not _DEVICE_DIR_COMPONENT.fullmatch(component) or component in (
            ".",
            "..",
        ):
            raise SelectionError(f"unsafe device directory: {device_dir!r}")
    return trimmed


def build_staged_manifest(
    forms: Sequence[dict[str, Any]],
    *,
    corpus_version: str,
    device_dir: str,
    splits: Sequence[str] = (),
    families: Sequence[str] = (),
    ids: Sequence[str] = (),
) -> dict[str, Any]:
    """Build the manifest the device test reads from the staging directory."""
    device_root = normalize_device_dir(device_dir)
    return {
        "schemaVersion": STAGED_SCHEMA_VERSION,
        "kind": "fex-de-corpus-staged-manifest",
        "corpusVersion": corpus_version,
        "selection": {
            "splits": list(splits) or list(SPLITS),
            "families": list(families),
            "ids": list(ids),
        },
        "deviceDirectory": device_root,
        "forms": [
            {
                **form,
                "sourcePath": f"{device_root}/{form['id']}.pdf",
            }
            for form in forms
        ],
    }


def write_json_atomic(path: Path, payload: Any) -> None:
    """Write deterministic JSON through a sibling temporary file."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    text = json.dumps(payload, indent=1, ensure_ascii=False) + "\n"
    temporary.write_text(text, encoding="utf-8")
    os.replace(temporary, path)


def prepare(
    manifest_path: Path,
    corpus_root: Path,
    *,
    splits: Sequence[str] = (),
    families: Sequence[str] = (),
    ids: Sequence[str] = (),
    device_dir: str = DEFAULT_DEVICE_DIR,
    check_page_count: bool = True,
    pdfinfo: str = "pdfinfo",
) -> dict[str, Any]:
    """Select, verify and assemble the staged manifest."""
    manifest = load_manifest(manifest_path)
    entries = select_entries(
        manifest, splits=splits, families=families, ids=ids
    )
    forms = verify_entries(
        corpus_root,
        entries,
        check_page_count=check_page_count,
        pdfinfo=pdfinfo,
    )
    corpus_version = manifest.get("corpusVersion")
    if not isinstance(corpus_version, str) or not corpus_version:
        raise SelectionError("manifest carries no corpusVersion")
    return build_staged_manifest(
        forms,
        corpus_version=corpus_version,
        device_dir=device_dir,
        splits=splits,
        families=families,
        ids=ids,
    )


def _default_corpus_root() -> Path | None:
    value = os.environ.get("FEX_DE_CORPUS_DIR")
    return Path(value) if value else None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Select FEX-DE corpus forms by split/family/id, verify their "
            "host-local bytes and emit the staged manifest."
        )
    )
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--corpus-root", type=Path, default=None)
    parser.add_argument("--split", action="append", choices=SPLITS, default=[])
    parser.add_argument("--family", action="append", default=[])
    parser.add_argument("--form", action="append", default=[])
    parser.add_argument("--device-dir", default=DEFAULT_DEVICE_DIR)
    parser.add_argument("--output", type=Path, default=None)
    parser.add_argument("--no-check-page-count", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    corpus_root = args.corpus_root or _default_corpus_root()
    if corpus_root is None:
        print(
            "select_corpus: --corpus-root or FEX_DE_CORPUS_DIR is required",
            file=sys.stderr,
        )
        return 2
    try:
        staged = prepare(
            args.manifest,
            corpus_root,
            splits=args.split,
            families=args.family,
            ids=args.form,
            device_dir=args.device_dir,
            check_page_count=not args.no_check_page_count,
        )
    except ToolUnavailable as exc:
        print(f"select_corpus: {exc}", file=sys.stderr)
        return 2
    except SelectionError as exc:
        print(f"select_corpus: {exc}", file=sys.stderr)
        return 1
    if args.output is not None:
        try:
            write_json_atomic(args.output, staged)
        except OSError as exc:
            print(f"select_corpus: cannot write {args.output}: {exc}", file=sys.stderr)
            return 1
    if args.json:
        print(json.dumps(staged, indent=1, ensure_ascii=False))
    else:
        print(
            f"selected={len(staged['forms'])} "
            f"corpus={staged['corpusVersion']}"
        )
        for form in staged["forms"]:
            print(
                f"{form['id']}\t{form['split']}\t{form['pageCount']}p\t"
                f"{form['sizeBytes']}B\t{form['sha256'][:12]}"
            )
        print("verified=ALL")
    return 0


if __name__ == "__main__":
    sys.exit(main())
