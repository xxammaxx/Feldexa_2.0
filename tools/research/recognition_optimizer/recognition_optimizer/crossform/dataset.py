"""Dataset and prediction-source loading for the cross-form evaluator.

Ground truth is loaded from the frozen ``fex-de-gt-artifact-manifest``
artifact (corpus GT schema 1.1.0). Prediction sources are production run
directories or a small index file. Every source is content-addressed so a
frozen baseline can detect a changed GT or a replaced prediction file.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Sequence

from ..benchmark.runs import (
    FieldGroundTruth, InputError, PredictionRun, load_field_ground_truth,
    load_prediction_run,
)


class CrossformError(ValueError):
    """Raised when a cross-form input violates the harness contract."""


@dataclass(frozen=True)
class FormEntry:
    """One GT form from the frozen manifest."""

    id: str
    family: str
    split: str
    gt_relpath: str
    gt_path: Path
    gt_sha256: str
    source_sha256: str
    page_count: int
    field_count: int
    label_required_count: int

    def public(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "family": self.family,
            "split": self.split,
            "gtSha256": self.gt_sha256,
            "sourcePdfSha256": self.source_sha256,
            "pageCount": self.page_count,
            "fieldCount": self.field_count,
            "labelRequiredCount": self.label_required_count,
        }


@dataclass(frozen=True)
class PredictionSource:
    """One discovered prediction record file."""

    form_id: str
    path: Path
    label: str
    sha256: str
    source_label: str
    head: str | None
    evidence_class: str | None

    def public(self) -> dict[str, Any]:
        return {
            "formId": self.form_id,
            "label": self.label,
            "sha256": self.sha256,
            "source": self.source_label,
            "head": self.head,
            "evidenceClass": self.evidence_class,
        }


@dataclass(frozen=True)
class Dataset:
    """The frozen GT artifact plus its content fingerprint."""

    root: Path
    artifact_label: str
    manifest_sha256: str
    extractor_version: str | None
    entries: tuple[FormEntry, ...]
    by_id: dict[str, FormEntry]
    fingerprint: str

    def load_truth(self, form_id: str) -> FieldGroundTruth:
        entry = self.by_id.get(form_id)
        if entry is None:
            raise CrossformError(f"unknown form id {form_id}")
        try:
            truth = load_field_ground_truth(entry.gt_path)
        except InputError as error:
            raise CrossformError(f"{form_id}: {error}") from error
        if len(truth.gt_fields) != entry.field_count:
            raise CrossformError(
                f"{form_id}: GT field count {len(truth.gt_fields)} != manifest "
                f"{entry.field_count}")
        return truth

    def public(self) -> dict[str, Any]:
        return {
            "artifact": self.artifact_label,
            "manifestSha256": self.manifest_sha256,
            "extractorVersion": self.extractor_version,
            "formCount": len(self.entries),
            "fieldCount": sum(entry.field_count for entry in self.entries),
            "fingerprint": self.fingerprint,
        }


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise CrossformError(f"input not found: {path}") from error
    except json.JSONDecodeError as error:
        raise CrossformError(f"input is not valid JSON: {path}") from error


def load_dataset(root: str | Path) -> Dataset:
    """Load and verify the cross-form GT artifact.

    The manifest fixes form ids, families and splits. When ``coverage.json`` is
    present its GT file hashes are verified, so a baseline cannot silently
    drift to a different label revision.
    """
    root = Path(root)
    manifest_path = root / "manifest.json"
    manifest = _read_json(manifest_path)
    if not isinstance(manifest, dict):
        raise CrossformError("GT manifest must be an object")
    if manifest.get("kind") != "fex-de-gt-artifact-manifest":
        raise CrossformError(
            "GT manifest kind must be fex-de-gt-artifact-manifest")
    raw_forms = manifest.get("forms")
    if not isinstance(raw_forms, list) or not raw_forms:
        raise CrossformError("GT manifest forms must be a non-empty list")

    coverage: dict[str, Any] = {}
    coverage_path = root / "coverage.json"
    if coverage_path.is_file():
        raw_coverage = _read_json(coverage_path)
        if isinstance(raw_coverage, dict):
            coverage = {item.get("id"): item
                        for item in raw_coverage.get("forms", [])
                        if isinstance(item, dict)}

    entries: list[FormEntry] = []
    seen: set[str] = set()
    for index, raw in enumerate(raw_forms):
        if not isinstance(raw, dict):
            raise CrossformError(f"forms[{index}] must be an object")
        form_id = raw.get("id")
        family = raw.get("family")
        split = raw.get("split")
        relpath = raw.get("path")
        if not all(isinstance(value, str) and value
                   for value in (form_id, family, split, relpath)):
            raise CrossformError(
                f"forms[{index}] needs string id, family, split and path")
        if form_id in seen:
            raise CrossformError(f"duplicate form id {form_id}")
        seen.add(form_id)
        path = root / relpath
        try:
            truth = load_field_ground_truth(path)
        except InputError as error:
            raise CrossformError(f"{form_id}: {error}") from error
        document = truth.document
        if document.family != family or document.split != split:
            raise CrossformError(
                f"{form_id}: GT family/split {document.family}/{document.split} "
                f"does not match manifest {family}/{split}")
        source_sha = raw.get("sha256")
        if not isinstance(source_sha, str) or document.source_sha256 != source_sha:
            raise CrossformError(
                f"{form_id}: GT source sha does not match manifest")
        counts = raw.get("counts") or {}
        field_count = len(truth.gt_fields)
        label_required = sum(1 for field in truth.gt_fields if field.label_required)
        if counts.get("paperFieldCount") not in (None, field_count):
            raise CrossformError(
                f"{form_id}: manifest paperFieldCount {counts.get('paperFieldCount')} "
                f"!= GT fields {field_count}")
        if counts.get("labelRequired") not in (None, label_required):
            raise CrossformError(
                f"{form_id}: manifest labelRequired {counts.get('labelRequired')} "
                f"!= GT label-required {label_required}")
        gt_sha = _sha256_file(path)
        expected_sha = (coverage.get(form_id) or {}).get("gtSha256")
        if expected_sha is not None and gt_sha != expected_sha:
            raise CrossformError(
                f"{form_id}: GT file sha {gt_sha} != coverage {expected_sha}")
        entries.append(FormEntry(
            id=form_id, family=family, split=split, gt_relpath=relpath,
            gt_path=path, gt_sha256=gt_sha, source_sha256=source_sha,
            page_count=len(document.pages), field_count=field_count,
            label_required_count=label_required,
        ))

    entries.sort(key=lambda entry: (entry.split, entry.family, entry.id))
    by_id = {entry.id: entry for entry in entries}
    fingerprint = _dataset_fingerprint(entries)
    return Dataset(
        root=root, artifact_label=root.name,
        manifest_sha256=_sha256_file(manifest_path),
        extractor_version=(manifest.get("extractorVersion")
                           if isinstance(manifest.get("extractorVersion"), str)
                           else None),
        entries=tuple(entries), by_id=by_id, fingerprint=fingerprint,
    )


def _dataset_fingerprint(entries: Iterable[FormEntry]) -> str:
    lines = [
        f"{entry.id}\t{entry.family}\t{entry.split}\t{entry.gt_sha256}\t"
        f"{entry.source_sha256}"
        for entry in entries
    ]
    return hashlib.sha256("\n".join(lines).encode("utf-8")).hexdigest()


def _run_metadata(directory: Path) -> tuple[str | None, str | None]:
    evidence_path = directory / "evidence.json"
    if not evidence_path.is_file():
        return None, None
    try:
        evidence = json.loads(evidence_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None, None
    if not isinstance(evidence, dict):
        return None, None
    head = evidence.get("head") if isinstance(evidence.get("head"), str) else None
    evidence_class = (evidence.get("evidenceClass")
                      if isinstance(evidence.get("evidenceClass"), str) else None)
    return head, evidence_class


def _form_files(directory: Path) -> list[Path]:
    forms_dir = directory / "forms"
    if forms_dir.is_dir():
        return sorted(forms_dir.glob("*.json"))
    return sorted(path for path in directory.glob("*.json")
                  if path.name not in {"predictions.json", "summary.json",
                                       "manifest.json", "coverage.json"})


def _resolve_path(path: Path, base: Path) -> Path:
    return path if path.is_absolute() else (base / path)


def _load_source_directory(
    directory: Path,
    *,
    source_label: str,
    head: str | None,
    evidence_class: str | None,
    collected: dict[str, PredictionSource],
    order: list[str],
) -> None:
    if not directory.is_dir():
        raise CrossformError(f"prediction directory not found: {directory}")
    if head is None and evidence_class is None:
        head, evidence_class = _run_metadata(directory)
    files = _form_files(directory)
    if not files:
        raise CrossformError(
            f"no prediction records in {directory} (expected <id>.json or forms/<id>.json)")
    for path in files:
        try:
            run = load_prediction_run(path)
        except InputError as error:
            raise CrossformError(f"{path}: {error}") from error
        form_id = run.form_id or path.stem
        if run.form_id is not None and run.form_id != path.stem:
            raise CrossformError(
                f"{path}: form id {run.form_id} does not match file name {path.stem}")
        if form_id in collected:
            raise CrossformError(
                f"duplicate prediction record for {form_id}: "
                f"{collected[form_id].path} and {path}")
        label = f"{source_label}/{path.parent.name}/{path.name}" if path.parent.name == "forms" \
            else f"{source_label}/{path.name}"
        collected[form_id] = PredictionSource(
            form_id=form_id, path=path, label=label,
            sha256=_sha256_file(path), source_label=source_label,
            head=head, evidence_class=evidence_class,
        )
        order.append(form_id)


def discover_predictions(paths: Sequence[str | Path]) -> dict[str, PredictionSource]:
    """Discover prediction records from run directories or an index file.

    An index file has ``{"sources": [{"root": <path>, "label": ..., "head": ...,
    "evidenceClass": ...}]}``. Relative roots resolve against the index file's
    directory. Each source directory contributes every ``<id>.json`` record
    below ``forms/`` or at its top level.
    """
    if not paths:
        raise CrossformError("at least one predictions path is required")
    collected: dict[str, PredictionSource] = {}
    order: list[str] = []
    seen_paths: set[Path] = set()
    for raw_path in paths:
        path = Path(raw_path)
        if not path.exists():
            raise CrossformError(f"predictions path not found: {path}")
        if path.is_dir():
            resolved = path.resolve()
            if resolved in seen_paths:
                continue
            seen_paths.add(resolved)
            _load_source_directory(
                path, source_label=path.name, head=None, evidence_class=None,
                collected=collected, order=order)
            continue
        index = _read_json(path)
        if not isinstance(index, dict) or not isinstance(index.get("sources"), list):
            raise CrossformError(
                f"{path}: not a prediction index (expected a sources list)")
        for index_entry in index["sources"]:
            if not isinstance(index_entry, dict):
                raise CrossformError(f"{path}: sources entries must be objects")
            root = index_entry.get("root")
            if not isinstance(root, str) or not root:
                raise CrossformError(f"{path}: source root must be a string")
            directory = _resolve_path(Path(root), path.parent)
            resolved = directory.resolve()
            if resolved in seen_paths:
                continue
            seen_paths.add(resolved)
            label = index_entry.get("label")
            if not isinstance(label, str) or not label:
                label = directory.name
            head = index_entry.get("head")
            evidence_class = index_entry.get("evidenceClass")
            _load_source_directory(
                directory, source_label=label,
                head=head if isinstance(head, str) else None,
                evidence_class=evidence_class if isinstance(evidence_class, str) else None,
                collected=collected, order=order)
    missing_order = [form_id for form_id in order if form_id not in collected]
    if missing_order:
        raise CrossformError(f"prediction records lost: {missing_order}")
    return collected
