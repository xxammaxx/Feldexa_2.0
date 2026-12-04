"""Dataset registry and split enforcement for the A/B/C/D benchmark.

The registry is built from the FEX-DE GT artifact manifest and the referenced
GT files. Every entry carries its family, split and source sha explicitly; a
family may not cross splits and a GT file must sit under its split directory
(the single documented exception is the Wohngeld reference lane).

Split policy is enforced by purpose, not by convention:

* ``development-tuning`` may read development forms only,
* ``validation-check`` may read development and validation forms,
* ``holdout-report`` may read every split.

Variant selection therefore cannot consult holdout results by construction.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Sequence

from .runs import InputError, load_field_ground_truth

SPLITS = ("development", "validation", "holdout")
SPLIT_ORDER = {name: index for index, name in enumerate(SPLITS)}
SPLIT_PURPOSES = {
    "development-tuning": frozenset({"development"}),
    "validation-check": frozenset({"development", "validation"}),
    "holdout-report": frozenset(SPLITS),
}
REFERENCE_LANES = {"wohngeld": "validation"}
VARIANTS = ("A", "B", "C", "D")
_SHA_LENGTH = 64
_HEX = set("0123456789abcdef")


class RegistryError(ValueError):
    """Raised when the dataset registry violates a split or sha contract."""


@dataclass(frozen=True)
class DatasetEntry:
    form_id: str
    family: str
    split: str
    source_sha256: str
    gt_relpath: str
    gt_sha256: str
    page_count: int
    field_count: int
    label_required_count: int
    label_verification: dict[str, int] = field(default_factory=dict)
    verification: dict[str, int] = field(default_factory=dict)

    def sort_key(self) -> tuple[int, str]:
        return (SPLIT_ORDER[self.split], self.form_id)

    def public(self) -> dict[str, Any]:
        return {
            "formId": self.form_id,
            "family": self.family,
            "split": self.split,
            "sourceSha256": self.source_sha256,
            "gtSha256": self.gt_sha256,
            "pageCount": self.page_count,
            "fieldCount": self.field_count,
            "labelRequiredCount": self.label_required_count,
            "labelVerification": dict(sorted(self.label_verification.items())),
            "verification": dict(sorted(self.verification.items())),
        }


def _sha(value: Any, path: str) -> str:
    if not isinstance(value, str) or len(value) != _SHA_LENGTH or set(value) - _HEX:
        raise RegistryError(f"{path} must be 64 lowercase hex characters")
    return value


def _count(value: Any, path: str) -> int:
    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
        raise RegistryError(f"{path} must be a non-negative integer")
    return value


def _sha256_of_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


class DatasetRegistry:
    def __init__(self, entries: Iterable[DatasetEntry]):
        ordered = sorted(entries, key=DatasetEntry.sort_key)
        ids: set[str] = set()
        families: dict[str, str] = {}
        for entry in ordered:
            if not entry.form_id:
                raise RegistryError("form id must not be empty")
            if entry.form_id in ids:
                raise RegistryError(f"duplicate form id {entry.form_id}")
            ids.add(entry.form_id)
            if entry.split not in SPLITS:
                raise RegistryError(f"{entry.form_id}: unknown split {entry.split}")
            previous = families.setdefault(entry.family, entry.split)
            if previous != entry.split:
                raise RegistryError(
                    f"family {entry.family} crosses splits {previous} and {entry.split}")
            directory = entry.gt_relpath.split("/", 1)[0]
            lane = REFERENCE_LANES.get(entry.family)
            expected = {entry.split}
            if lane is not None:
                expected.add(entry.family)
            if directory not in expected:
                raise RegistryError(
                    f"{entry.form_id}: GT path {entry.gt_relpath!r} is not under "
                    f"its split directory {entry.split!r}")
        self.entries: tuple[DatasetEntry, ...] = tuple(ordered)
        self.by_id = {entry.form_id: entry for entry in self.entries}

    def __len__(self) -> int:
        return len(self.entries)

    def get(self, form_id: str) -> DatasetEntry:
        try:
            return self.by_id[form_id]
        except KeyError as error:
            raise RegistryError(f"unknown form id {form_id}") from error

    def for_split(self, split: str) -> list[DatasetEntry]:
        return [entry for entry in self.entries if entry.split == split]

    def summary(self) -> dict[str, Any]:
        by_split = {split: len(self.for_split(split)) for split in SPLITS}
        by_family: dict[str, dict[str, Any]] = {}
        for entry in self.entries:
            bucket = by_family.setdefault(entry.family, {"split": entry.split, "forms": 0,
                                                         "fields": 0})
            bucket["forms"] += 1
            bucket["fields"] += entry.field_count
        return {
            "formCount": len(self.entries),
            "bySplit": by_split,
            "byFamily": dict(sorted(by_family.items())),
            "fieldCount": sum(entry.field_count for entry in self.entries),
        }

    def assert_split_allowed(self, form_id: str, purpose: str) -> DatasetEntry:
        if purpose not in SPLIT_PURPOSES:
            raise RegistryError(f"unknown purpose {purpose}")
        entry = self.get(form_id)
        if entry.split not in SPLIT_PURPOSES[purpose]:
            raise RegistryError(
                f"{form_id}: split {entry.split} is not allowed for {purpose}")
        return entry

    def selectable_entries(self) -> list[DatasetEntry]:
        """Entries a variant may be selected on: development only."""
        return [entry for entry in self.entries if entry.split == "development"]


def build_registry(gt_manifest: str | Path, gt_root: str | Path,
                   *, verify_gt_sha: bool = False) -> DatasetRegistry:
    manifest_path = Path(gt_manifest)
    root = Path(gt_root)
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise RegistryError(f"GT manifest not found: {manifest_path.name}") from error
    except json.JSONDecodeError as error:
        raise RegistryError(f"GT manifest is not JSON: {manifest_path.name}") from error
    if not isinstance(manifest, dict):
        raise RegistryError("GT manifest must be an object")
    if manifest.get("kind") != "fex-de-gt-artifact-manifest":
        raise RegistryError("GT manifest kind must be fex-de-gt-artifact-manifest")
    forms = manifest.get("forms")
    if not isinstance(forms, list) or not forms:
        raise RegistryError("GT manifest forms must be a non-empty list")
    entries: list[DatasetEntry] = []
    for index, raw in enumerate(forms):
        if not isinstance(raw, dict):
            raise RegistryError(f"forms[{index}] must be an object")
        form_id = raw.get("id")
        family = raw.get("family")
        split = raw.get("split")
        relpath = raw.get("path")
        if not all(isinstance(value, str) and value for value in (form_id, family, split, relpath)):
            raise RegistryError(f"forms[{index}] needs id, family, split and path")
        if split not in SPLITS:
            raise RegistryError(f"forms[{index}].split {split!r} is unknown")
        source_sha = _sha(raw.get("sha256"), f"forms[{index}].sha256")
        path = root / relpath
        try:
            truth = load_field_ground_truth(path)
        except InputError as error:
            raise RegistryError(f"{form_id}: {error}") from error
        document = truth.document
        if document.family != family:
            raise RegistryError(f"{form_id}: GT family {document.family} != manifest {family}")
        if document.split != split:
            raise RegistryError(f"{form_id}: GT split {document.split} != manifest {split}")
        if document.source_sha256 != source_sha:
            raise RegistryError(
                f"{form_id}: GT source sha {document.source_sha256} != manifest {source_sha}")
        gt_sha = _sha256_of_file(path)
        if verify_gt_sha:
            expected = raw.get("gtSha256")
            if expected is not None and _sha(expected, f"forms[{index}].gtSha256") != gt_sha:
                raise RegistryError(f"{form_id}: GT file sha mismatch")
        counts = raw.get("counts") or {}
        label_verification = (counts.get("labelVerification") or {})
        verification = (counts.get("verification") or {})
        entries.append(DatasetEntry(
            form_id=form_id, family=family, split=split, source_sha256=source_sha,
            gt_relpath=relpath, gt_sha256=gt_sha,
            page_count=len(document.pages),
            field_count=len(truth.gt_fields),
            label_required_count=sum(1 for item in truth.gt_fields if item.label_required),
            label_verification={str(k): _count(v, "labelVerification") for k, v in label_verification.items()},
            verification={str(k): _count(v, "verification") for k, v in verification.items()},
        ))
    return DatasetRegistry(entries)


@dataclass(frozen=True)
class RunReference:
    form_id: str
    variant: str
    path: Path
    path_label: str
    source_sha256: str
    evidence_class: str | None

    def public(self) -> dict[str, Any]:
        return {
            "formId": self.form_id,
            "variant": self.variant,
            "pathLabel": self.path_label,
            "sourceSha256": self.source_sha256,
            "evidenceClass": self.evidence_class,
        }


@dataclass(frozen=True)
class RunMismatch:
    form_id: str
    variant: str
    path_label: str
    reason: str
    detail: str

    def public(self) -> dict[str, Any]:
        return {"formId": self.form_id, "variant": self.variant,
                "pathLabel": self.path_label, "reason": self.reason,
                "detail": self.detail}


class RunIndex:
    def __init__(self, references: dict[tuple[str, str], RunReference],
                 mismatches: Sequence[RunMismatch] = ()):
        self.references = references
        self.mismatches = tuple(mismatches)

    def get(self, form_id: str, variant: str = "A") -> RunReference | None:
        return self.references.get((form_id, variant))

    def public(self) -> dict[str, Any]:
        return {
            "runs": [self.references[key].public() for key in sorted(self.references)],
            "excluded": [item.public() for item in self.mismatches],
        }


def load_run_index(path: str | Path, registry: DatasetRegistry,
                   *, allow_missing: bool = False) -> RunIndex:
    index_path = Path(path)
    try:
        data = json.loads(index_path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise RegistryError(f"run index not found: {index_path.name}") from error
    except json.JSONDecodeError as error:
        raise RegistryError(f"run index is not JSON: {index_path.name}") from error
    if not isinstance(data, dict) or data.get("schemaVersion") != 1:
        raise RegistryError("run index must be an object with schemaVersion 1")
    runs = data.get("runs")
    if not isinstance(runs, dict):
        raise RegistryError("run index runs must be an object")
    references: dict[tuple[str, str], RunReference] = {}
    mismatches: list[RunMismatch] = []
    raw_excluded = data.get("excluded", [])
    if not isinstance(raw_excluded, list):
        raise RegistryError("run index excluded must be a list")
    for index, raw in enumerate(raw_excluded):
        if not isinstance(raw, dict):
            raise RegistryError(f"excluded[{index}] must be an object")
        form_id = raw.get("formId")
        if form_id not in registry.by_id:
            raise RegistryError(f"excluded[{index}] names unknown form id {form_id}")
        reason = raw.get("reason")
        if not isinstance(reason, str) or not reason:
            raise RegistryError(f"excluded[{index}].reason must be non-empty")
        path_label = str(raw.get("pathLabel") or raw.get("path") or "")
        variant = str(raw.get("variant") or "A")
        detail = str(raw.get("note") or "")
        mismatches.append(RunMismatch(form_id, variant, path_label, reason, detail))
    for form_id, variants in runs.items():
        if form_id not in registry.by_id:
            raise RegistryError(f"run index names unknown form id {form_id}")
        if not isinstance(variants, dict):
            raise RegistryError(f"run index {form_id} must map variant -> run")
        for variant, raw in variants.items():
            if variant not in VARIANTS:
                raise RegistryError(f"run index {form_id}: unknown variant {variant}")
            if not isinstance(raw, dict) or not isinstance(raw.get("path"), str):
                raise RegistryError(f"run index {form_id}.{variant} needs a path")
            path_label = raw.get("pathLabel") or Path(raw["path"]).name
            run_path = Path(raw["path"])
            if not run_path.is_absolute():
                run_path = (index_path.parent / run_path).resolve()
            if not run_path.exists():
                if allow_missing:
                    mismatches.append(RunMismatch(
                        form_id, variant, path_label, "missing-run", "run file is absent"))
                    continue
                raise RegistryError(f"run file not found for {form_id}.{variant}")
            declared_sha = raw.get("sourceSha256")
            if declared_sha is not None:
                declared_sha = _sha(declared_sha, f"runs.{form_id}.{variant}.sourceSha256")
            reference = RunReference(
                form_id=form_id, variant=variant, path=run_path,
                path_label=path_label, source_sha256=declared_sha or "",
                evidence_class=raw.get("evidenceClass"),
            )
            entry = registry.by_id[form_id]
            if declared_sha is None:
                raise RegistryError(
                    f"run index {form_id}.{variant} must declare sourceSha256")
            if declared_sha != entry.source_sha256:
                mismatches.append(RunMismatch(
                    form_id, variant, path_label, "source-sha-mismatch",
                    f"run {declared_sha[:12]} != GT {entry.source_sha256[:12]}"))
                continue
            references[(form_id, variant)] = reference
    return RunIndex(references, mismatches)
