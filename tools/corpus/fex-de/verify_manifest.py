#!/usr/bin/env python3
"""Verify the frozen FEX-DE reference corpus manifest against its bytes.

The manifest records metadata only: the official PDFs stay host-local and are
never committed. This verifier is fail-closed. It checks the JSON Schema
profile in ``manifest.schema.json`` and then re-derives every claim that can be
derived independently:

* every ``localPath`` resolves inside the corpus root (no absolute path, no
  ``..`` escape) and exists;
* every SHA-256 and byte size is recomputed from the file bytes;
* every page count agrees between poppler ``pdfinfo`` and ``qpdf``;
* every page size, rotation and PDF version is re-derived with ``pdfinfo``;
* provenance is re-validated (HTTPS source/download URLs, publisher, family
  path, unique download URL) and every ``httpStatus`` is the recorded 200;
* every AcroForm field count, filled-value count and filled-value kind agrees
  with ``qpdf --json``; a calculated zero is accepted only after resolving its
  ``/AA /C`` action and confirming ``AFSimple_Calculate``; a form filled with
  text values fails;
* the text layer and AcroForm values are re-scanned with ``pdftotext`` and the
  shared pattern scanner; the recorded match counts/categories must match and
  any ``personal-data`` match fails;
* the manifest contains no ground-truth geometry keys or coordinate arrays and
  no personal-data keys or patterns;
* ids, checksums, paths, titles, families and template lineages are unique
  where the corpus requires independence;
* summary counts and split membership are re-derived from the entries, and no
  family or template lineage crosses a development/validation/holdout split;
* no PDF is tracked inside the manifest directory.

Usage:
    FEX_DE_CORPUS_DIR=/path/to/corpus \\
      python3 tools/corpus/fex-de/verify_manifest.py

Exit codes:
    0  manifest and host-local PDFs verified
    1  verification failure
    2  usage error or a required host tool is unavailable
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
from urllib.parse import urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fex_de_common import (  # noqa: E402  (path bootstrap for script/test use)
    ALLOWED_VALUE_KINDS,
    SPLITS,
    TEXT_SCAN_METHOD,
    CalculationProbeError,
    classify_field_value,
    field_calculation_action,
    is_calculate_action,
    is_numeric_zero,
    scan_text_personal_data,
    strip_unicode_prefix,
    text_layer_evidence,
)

SCHEMA_PATH = Path(__file__).with_name("manifest.schema.json")
DEFAULT_MANIFEST = Path(__file__).with_name("manifest.json")
DEFAULT_MIN_FORMS = 50
DEFAULT_MIN_FAMILIES = 5
REQUIRED_TOOLS = ("pdfinfo", "pdftotext", "qpdf")

# Exact, normalised key names. Substring matching would reject legitimate keys
# such as ``pageCount`` or ``textLayerPersonalData``.
FORBIDDEN_GEOMETRY_KEYS = frozenset(
    {
        "bbox",
        "bboxes",
        "box",
        "boxes",
        "rect",
        "rects",
        "rectangle",
        "rectangles",
        "coordinates",
        "coords",
        "fieldbbox",
        "fieldbboxes",
        "fieldrect",
        "fieldrects",
        "fieldcoordinates",
        "groundtruth",
        "groundtruthboxes",
        "gt",
        "polygon",
        "polygons",
        "quad",
        "quads",
        "referenceboxes",
        "referencecoordinates",
        "textboxes",
    }
)
FORBIDDEN_PERSONAL_KEYS = frozenset(
    {
        "address",
        "birthdate",
        "birthday",
        "email",
        "firstname",
        "firstpagestext",
        "fullname",
        "givenname",
        "iban",
        "lastname",
        "name",
        "phone",
        "postalcode",
        "socialsecuritynumber",
        "street",
        "surname",
        "taxid",
        "textlayer",
        "values",
        "filledvalues",
    }
)
PERSONAL_PATTERNS = (
    re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+"),
    re.compile(r"\b[A-Z]{2}\d{2}(?:\s?\d{4}){3,}\b"),
    re.compile(r"\+\d{2}[\d /-]{8,}"),
)


class VerificationError(Exception):
    """The manifest or the host-local corpus violates a contract."""


class ToolUnavailable(Exception):
    """A required host verification tool is missing."""


def _canonical(value: Any) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


def _normalise_key(key: str) -> str:
    return re.sub(r"[^a-z0-9]", "", key.lower())


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _json_type_matches(instance: Any, expected: str) -> bool:
    if expected == "object":
        return isinstance(instance, dict)
    if expected == "array":
        return isinstance(instance, list)
    if expected == "string":
        return isinstance(instance, str)
    if expected == "integer":
        return isinstance(instance, int) and not isinstance(instance, bool)
    if expected == "number":
        return _is_number(instance)
    if expected == "boolean":
        return isinstance(instance, bool)
    if expected == "null":
        return instance is None
    raise VerificationError(f"unsupported schema type: {expected}")


def _resolve_ref(root: dict[str, Any], ref: str) -> dict[str, Any]:
    if not ref.startswith("#/"):
        raise VerificationError(f"unsupported schema $ref: {ref}")
    node: Any = root
    for part in ref[2:].split("/"):
        if not isinstance(node, dict) or part not in node:
            raise VerificationError(f"unresolvable schema $ref: {ref}")
        node = node[part]
    if not isinstance(node, dict):
        raise VerificationError(f"schema $ref does not resolve to an object: {ref}")
    return node


def validate_schema(
    instance: Any,
    schema: dict[str, Any],
    root: dict[str, Any],
    path: str = "$",
) -> None:
    """Validate the JSON-Schema subset used by ``manifest.schema.json``.

    The verifier deliberately supports only the assertions the manifest schema
    declares, so an unsupported keyword can never be silently ignored.
    """
    known = {
        "$schema",
        "$id",
        "$defs",
        "$ref",
        "title",
        "description",
        "type",
        "const",
        "enum",
        "required",
        "properties",
        "patternProperties",
        "additionalProperties",
        "items",
        "minItems",
        "uniqueItems",
        "minimum",
        "exclusiveMinimum",
        "maximum",
        "minLength",
        "pattern",
    }
    unsupported = set(schema) - known
    if unsupported:
        raise VerificationError(
            f"{path}: unsupported schema keywords {sorted(unsupported)}"
        )

    if "$ref" in schema:
        validate_schema(instance, _resolve_ref(root, schema["$ref"]), root, path)
        return

    if "type" in schema:
        expected = schema["type"]
        expected_types = [expected] if isinstance(expected, str) else list(expected)
        if not any(_json_type_matches(instance, item) for item in expected_types):
            raise VerificationError(
                f"{path}: expected {expected_types}, got {type(instance).__name__}"
            )

    if "const" in schema and instance != schema["const"]:
        raise VerificationError(
            f"{path}: expected constant {schema['const']!r}, got {instance!r}"
        )
    if "enum" in schema and instance not in schema["enum"]:
        raise VerificationError(
            f"{path}: value {instance!r} is not one of {schema['enum']}"
        )

    if isinstance(instance, dict):
        required = schema.get("required", [])
        for key in required:
            if key not in instance:
                raise VerificationError(f"{path}: missing required key {key!r}")
        properties = schema.get("properties", {})
        pattern_properties = schema.get("patternProperties", {})
        additional = schema.get("additionalProperties", True)
        for key, value in instance.items():
            if key in properties:
                validate_schema(value, properties[key], root, f"{path}.{key}")
                continue
            matched = [
                child
                for pattern, child in pattern_properties.items()
                if re.search(pattern, key)
            ]
            if matched:
                for child in matched:
                    validate_schema(value, child, root, f"{path}.{key}")
                continue
            if additional is False:
                raise VerificationError(f"{path}: unexpected key {key!r}")
            if isinstance(additional, dict):
                validate_schema(value, additional, root, f"{path}.{key}")

    if isinstance(instance, list):
        if "minItems" in schema and len(instance) < schema["minItems"]:
            raise VerificationError(
                f"{path}: expected at least {schema['minItems']} items, "
                f"got {len(instance)}"
            )
        if schema.get("uniqueItems"):
            canonical = [_canonical(item) for item in instance]
            if len(set(canonical)) != len(canonical):
                raise VerificationError(f"{path}: items are not unique")
        if "items" in schema:
            for index, item in enumerate(instance):
                validate_schema(item, schema["items"], root, f"{path}[{index}]")

    if isinstance(instance, str):
        if "minLength" in schema and len(instance) < schema["minLength"]:
            raise VerificationError(
                f"{path}: string shorter than {schema['minLength']}"
            )
        if "pattern" in schema and re.search(schema["pattern"], instance) is None:
            raise VerificationError(
                f"{path}: {instance!r} does not match {schema['pattern']!r}"
            )

    if _is_number(instance):
        if "minimum" in schema and instance < schema["minimum"]:
            raise VerificationError(f"{path}: {instance} < {schema['minimum']}")
        if "exclusiveMinimum" in schema and instance <= schema["exclusiveMinimum"]:
            raise VerificationError(
                f"{path}: {instance} <= {schema['exclusiveMinimum']}"
            )
        if "maximum" in schema and instance > schema["maximum"]:
            raise VerificationError(f"{path}: {instance} > {schema['maximum']}")


def _walk_values(node: Any, path: str = "$"):
    yield path, node
    if isinstance(node, dict):
        for key, value in node.items():
            yield from _walk_values(value, f"{path}.{key}")
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from _walk_values(value, f"{path}[{index}]")


def _reject_geometry_and_personal(manifest: dict[str, Any]) -> None:
    for path, value in _walk_values(manifest):
        key = path.rsplit(".", 1)[-1]
        normalised = _normalise_key(key)
        if normalised in FORBIDDEN_GEOMETRY_KEYS:
            raise VerificationError(f"{path}: ground-truth geometry key is forbidden")
        if normalised in FORBIDDEN_PERSONAL_KEYS:
            raise VerificationError(f"{path}: personal-data key is forbidden")
        if (
            isinstance(value, list)
            and len(value) == 4
            and all(_is_number(item) for item in value)
        ):
            raise VerificationError(
                f"{path}: coordinate-like four-number array is forbidden"
            )
        if isinstance(value, str):
            for pattern in PERSONAL_PATTERNS:
                match = pattern.search(value)
                if match:
                    raise VerificationError(
                        f"{path}: personal-data-like string pattern is forbidden"
                    )


def _pdfinfo(pdf: Path) -> dict[str, Any]:
    """Re-derive page count, first-page size, rotation and PDF version."""
    pdfinfo = shutil.which("pdfinfo")
    qpdf = shutil.which("qpdf")
    if not pdfinfo:
        raise ToolUnavailable("pdfinfo (poppler-utils) is required")
    if not qpdf:
        raise ToolUnavailable("qpdf is required")
    info = subprocess.run(
        [pdfinfo, str(pdf)], capture_output=True, text=True
    )
    if info.returncode != 0:
        raise VerificationError(f"pdfinfo failed on {pdf}: {info.stderr.strip()}")

    pages = re.search(r"^Pages:\s*(\d+)\s*$", info.stdout, re.MULTILINE)
    size = re.search(
        r"^Page size:\s*([\d.]+)\s*x\s*([\d.]+)\s*pts",
        info.stdout,
        re.MULTILINE,
    )
    version = re.search(r"^PDF version:\s*([\d.]+)\s*$", info.stdout, re.MULTILINE)
    rotation = re.search(r"^Page rot:\s*(\d+)\s*$", info.stdout, re.MULTILINE)
    if not pages or not size or not version:
        raise VerificationError(f"pdfinfo output is incomplete for {pdf}")
    info_pages = int(pages.group(1))

    shown = subprocess.run(
        [qpdf, "--show-npages", str(pdf)], capture_output=True, text=True
    )
    # A malformed-but-readable stream makes qpdf exit 3 after printing the
    # page count; only accept that warning mode when a count is present.
    if shown.returncode not in (0, 3):
        raise VerificationError(
            f"qpdf --show-npages failed on {pdf}: {shown.stderr.strip()}"
        )
    match = re.search(r"(\d+)", shown.stdout)
    if not match:
        raise VerificationError(f"qpdf --show-npages printed no count for {pdf}")
    qpdf_pages = int(match.group(1))
    if info_pages != qpdf_pages:
        raise VerificationError(
            f"{pdf}: pdfinfo={info_pages} pages, qpdf={qpdf_pages} pages"
        )
    return {
        "pageCount": info_pages,
        "widthPt": float(size.group(1)),
        "heightPt": float(size.group(2)),
        "pdfVersion": version.group(1),
        "rotation": int(rotation.group(1)) if rotation else 0,
    }


def _pdf_text(pdf: Path) -> str:
    pdftotext = shutil.which("pdftotext")
    if not pdftotext:
        raise ToolUnavailable("pdftotext (poppler-utils) is required")
    completed = subprocess.run(
        [pdftotext, "-enc", "UTF-8", "-q", str(pdf), "-"],
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        raise VerificationError(
            f"pdftotext failed on {pdf}: {completed.stderr.strip()[:300]}"
        )
    return completed.stdout


def _verify_provenance(entry: dict[str, Any]) -> None:
    """Re-validate the recorded provenance without fetching the URLs.

    Live HTTP status cannot be re-derived from the PDF bytes, so the verifier
    checks the recorded provenance shape and the internally checkable claims:
    HTTPS URLs with a host, a non-blank publisher, a localPath under the
    family directory, and the schema-pinned HTTP 200 status. A live HTTP
    re-check would make verification network-dependent and non-deterministic.
    """
    entry_id = entry["id"]
    if not entry["publisher"].strip():
        raise VerificationError(f"{entry_id}: publisher is blank")
    if entry["httpStatus"] != 200:
        raise VerificationError(f"{entry_id}: httpStatus is not 200")
    for key in ("sourcePage", "downloadUrl"):
        parsed = urlparse(entry[key])
        if parsed.scheme != "https":
            raise VerificationError(f"{entry_id}: {key} is not HTTPS")
        if not parsed.hostname or "." not in parsed.hostname:
            raise VerificationError(f"{entry_id}: {key} has no valid host")
        if parsed.username or parsed.password:
            raise VerificationError(
                f"{entry_id}: {key} contains URL credentials"
            )
    family_dir = Path(entry["localPath"]).parts[0]
    if family_dir != entry["family"]:
        raise VerificationError(
            f"{entry_id}: localPath directory {family_dir!r} does not match "
            f"family {entry['family']!r}"
        )


def _acroform_fields(pdf: Path) -> list[dict[str, Any]]:
    qpdf = shutil.which("qpdf")
    if not qpdf:
        raise ToolUnavailable("qpdf is required")
    completed = subprocess.run(
        [qpdf, "--json", "--json-key=acroform", str(pdf)],
        capture_output=True,
        text=True,
    )
    if completed.returncode not in (0, 3):
        raise VerificationError(
            f"qpdf acroform extraction failed on {pdf}: "
            f"{completed.stderr.strip()}"
        )
    if not completed.stdout.strip():
        raise VerificationError(f"qpdf acroform output is empty for {pdf}")
    try:
        payload = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        raise VerificationError(
            f"qpdf acroform output is not JSON for {pdf}: {error}"
        ) from error
    fields = payload.get("acroform", {}).get("fields", [])
    if not isinstance(fields, list):
        raise VerificationError(f"qpdf acroform fields are not a list for {pdf}")
    return fields


def _verify_entry_file(entry: dict[str, Any], corpus_root: Path) -> dict[str, Any]:
    local_path = entry["localPath"]
    relative = Path(local_path)
    if relative.is_absolute() or ".." in relative.parts:
        raise VerificationError(
            f"{entry['id']}: unsafe localPath {local_path!r}"
        )
    resolved = (corpus_root / relative).resolve()
    if not resolved.is_relative_to(corpus_root):
        raise VerificationError(
            f"{entry['id']}: localPath escapes the corpus root: {local_path!r}"
        )
    if not resolved.is_file():
        raise VerificationError(f"{entry['id']}: missing PDF {local_path!r}")

    data = resolved.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != entry["sha256"]:
        raise VerificationError(
            f"{entry['id']}: sha256 mismatch "
            f"(manifest {entry['sha256'][:12]}, actual {digest[:12]})"
        )
    if len(data) != entry["sizeBytes"]:
        raise VerificationError(
            f"{entry['id']}: size mismatch "
            f"(manifest {entry['sizeBytes']}, actual {len(data)})"
        )
    _verify_provenance(entry)
    info = _pdfinfo(resolved)
    pages = info["pageCount"]
    if pages != entry["pageCount"]:
        raise VerificationError(
            f"{entry['id']}: page count mismatch "
            f"(manifest {entry['pageCount']}, actual {pages})"
        )
    for axis, key in (("widthPt", "widthPt"), ("heightPt", "heightPt")):
        actual = round(info[axis], 2)
        if abs(actual - entry["pageSize"][key]) > 0.011:
            raise VerificationError(
                f"{entry['id']}: pageSize.{key} is "
                f"{entry['pageSize'][key]}, actual {actual}"
            )
    if info["rotation"] != entry["rotation"]:
        raise VerificationError(
            f"{entry['id']}: rotation is {entry['rotation']}, "
            f"actual {info['rotation']}"
        )
    if info["pdfVersion"] != entry["pdfVersion"]:
        raise VerificationError(
            f"{entry['id']}: pdfVersion is {entry['pdfVersion']}, "
            f"actual {info['pdfVersion']}"
        )

    fields = _acroform_fields(resolved)
    field_types = Counter(field.get("fieldtype", "/unknown") for field in fields)
    if dict(sorted(field_types.items())) != dict(
        sorted(entry["acroForm"]["fieldTypes"].items())
    ):
        raise VerificationError(
            f"{entry['id']}: AcroForm field-type counts differ from qpdf"
        )
    if len(fields) != entry["acroForm"]["fieldCount"]:
        raise VerificationError(
            f"{entry['id']}: AcroForm field count differs from qpdf"
        )
    classifications: list[str] = []
    for field in fields:
        verified = False
        if is_numeric_zero(field.get("value")):
            try:
                action = field_calculation_action(resolved, field)
            except CalculationProbeError as error:
                raise VerificationError(
                    f"{entry['id']}: cannot inspect calculation action: {error}"
                ) from error
            verified = action is not None and is_calculate_action(action)
        kind = classify_field_value(
            field, calculated_zero_verified=verified
        )
        if kind:
            classifications.append(kind)
    filled = len(classifications)
    if filled != entry["acroForm"]["filledWidgetValues"]:
        raise VerificationError(
            f"{entry['id']}: filled AcroForm value count differs from qpdf"
        )
    if filled != entry["blankEvidence"]["filledWidgetValues"]:
        raise VerificationError(
            f"{entry['id']}: blankEvidence filled value count differs from qpdf"
        )
    kinds = set(classifications)
    if "other" in kinds:
        raise VerificationError(
            f"{entry['id']}: a non-default AcroForm value is present; "
            "a filled or personal form is not allowed"
        )
    if not kinds <= ALLOWED_VALUE_KINDS:
        raise VerificationError(
            f"{entry['id']}: unexpected filled value kinds {sorted(kinds)}"
        )
    if kinds != set(entry["blankEvidence"]["filledValueKinds"]):
        raise VerificationError(
            f"{entry['id']}: blankEvidence filled value kinds differ from qpdf"
        )
    if entry["acroForm"]["present"] != bool(fields):
        raise VerificationError(
            f"{entry['id']}: AcroForm presence flag differs from qpdf"
        )

    value_text = "\n".join(
        line
        for field in fields
        for line in (
            strip_unicode_prefix(field.get("value")),
            strip_unicode_prefix(field.get("defaultvalue")),
        )
    )
    scan = text_layer_evidence(
        scan_text_personal_data(_pdf_text(resolved) + "\n" + value_text)
    )
    stored_scan = entry["blankEvidence"]["textLayerScan"]
    if stored_scan["method"] != TEXT_SCAN_METHOD:
        raise VerificationError(
            f"{entry['id']}: textLayerScan.method is "
            f"{stored_scan['method']!r}, expected {TEXT_SCAN_METHOD!r}"
        )
    for key in (
        "personalDataMatches",
        "personalDataCategories",
        "contextualMatches",
    ):
        if stored_scan[key] != scan[key]:
            raise VerificationError(
                f"{entry['id']}: textLayerScan.{key} is "
                f"{stored_scan[key]!r}, actual {scan[key]!r}"
            )
    if scan["personalDataMatches"]:
        raise VerificationError(
            f"{entry['id']}: text layer contains "
            f"{scan['personalDataMatches']} personal-data match(es) "
            f"({', '.join(scan['personalDataCategories'])})"
        )
    if entry["blankEvidence"]["textLayerPersonalData"] is not False:
        raise VerificationError(
            f"{entry['id']}: textLayerPersonalData must be false"
        )

    return {
        "sha256": True,
        "sizeBytes": True,
        "pageCount": pages,
        "acroFormFields": len(fields),
        "filledWidgetValues": filled,
        "textLayerPersonalData": scan["personalDataMatches"],
    }


def _verify_summary_and_splits(manifest: dict[str, Any]) -> dict[str, Any]:
    entries = manifest["entries"]
    ids = [entry["id"] for entry in entries]
    hashes = [entry["sha256"] for entry in entries]
    paths = [entry["localPath"] for entry in entries]
    downloads = [entry["downloadUrl"] for entry in entries]
    logical = [
        (entry["templateLineage"], entry["title"], entry["version"])
        for entry in entries
    ]
    for label, values in (
        ("id", ids),
        ("sha256", hashes),
        ("localPath", paths),
        ("downloadUrl", downloads),
        ("lineage/title/version", logical),
    ):
        duplicates = [
            value for value, count in Counter(values).items() if count > 1
        ]
        if duplicates:
            raise VerificationError(
                f"duplicate {label} entries: {duplicates[:3]}"
            )

    family_splits: dict[str, set[str]] = {}
    lineage_splits: dict[str, set[str]] = {}
    for entry in entries:
        family_splits.setdefault(entry["family"], set()).add(entry["split"])
        lineage_splits.setdefault(entry["templateLineage"], set()).add(
            entry["split"]
        )
    for family, splits in family_splits.items():
        if len(splits) > 1:
            raise VerificationError(
                f"family {family!r} crosses splits {sorted(splits)}"
            )
    for lineage, splits in lineage_splits.items():
        if len(splits) > 1:
            raise VerificationError(
                f"template lineage {lineage!r} crosses splits {sorted(splits)}"
            )

    family_counts = Counter(entry["family"] for entry in entries)
    split_counts = Counter(entry["split"] for entry in entries)
    summary = manifest["summary"]
    expected = {
        "formCount": len(entries),
        "familyCount": len(family_counts),
        "pageCount": sum(entry["pageCount"] for entry in entries),
        "familyCounts": dict(sorted(family_counts.items())),
        "splitCounts": {name: split_counts.get(name, 0) for name in SPLITS},
        "verifiedSha256": sum(
            1 for entry in entries if entry["verification"]["sha256"] is True
        ),
        "verifiedPageCounts": sum(
            1 for entry in entries if entry["verification"]["pageCount"] is True
        ),
        "blankFormCount": sum(
            1
            for entry in entries
            if entry["blankEvidence"]["textLayerPersonalData"] is False
            and set(entry["blankEvidence"]["filledValueKinds"])
            <= ALLOWED_VALUE_KINDS
        ),
    }
    for key, value in expected.items():
        if summary[key] != value:
            raise VerificationError(
                f"summary.{key} is {summary[key]!r}, expected {value!r}"
            )

    for split in SPLITS:
        node = manifest["splits"][split]
        expected_ids = sorted(
            entry["id"] for entry in entries if entry["split"] == split
        )
        expected_families = sorted(
            {entry["family"] for entry in entries if entry["split"] == split}
        )
        if node["count"] != len(expected_ids):
            raise VerificationError(
                f"splits.{split}.count is {node['count']}, "
                f"expected {len(expected_ids)}"
            )
        if sorted(node["ids"]) != expected_ids:
            raise VerificationError(f"splits.{split}.ids do not match entries")
        if sorted(node["families"]) != expected_families:
            raise VerificationError(
                f"splits.{split}.families do not match entries"
            )

    if "exclusions" in manifest:
        exclusions = manifest["exclusions"]
        if exclusions["count"] != len(exclusions["items"]):
            raise VerificationError("exclusions.count does not match items")
        exclusion_hashes = [item["sha256"] for item in exclusions["items"]]
        if len(set(exclusion_hashes)) != len(exclusion_hashes):
            raise VerificationError("duplicate exclusion sha256")
        overlap = set(exclusion_hashes) & set(hashes)
        if overlap:
            raise VerificationError(
                f"excluded checksum occurs in entries: {sorted(overlap)[:3]}"
            )

    return {
        "familyCounts": expected["familyCounts"],
        "splitCounts": expected["splitCounts"],
    }


def verify_manifest(
    manifest_path: Path,
    corpus_dir: Path,
    *,
    schema_path: Path = SCHEMA_PATH,
    minimum_forms: int = DEFAULT_MIN_FORMS,
    minimum_families: int = DEFAULT_MIN_FAMILIES,
) -> dict[str, Any]:
    for tool in REQUIRED_TOOLS:
        if not shutil.which(tool):
            raise ToolUnavailable(f"{tool} is required for verification")
    if not manifest_path.is_file():
        raise VerificationError(f"manifest not found: {manifest_path}")
    if not schema_path.is_file():
        raise VerificationError(f"schema not found: {schema_path}")
    if not corpus_dir.is_dir():
        raise VerificationError(f"corpus directory not found: {corpus_dir}")

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        schema = json.loads(schema_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        raise VerificationError(f"JSON parse error: {error}") from error

    validate_schema(manifest, schema, schema)
    if manifest["schemaVersion"] != "1.1.0":
        raise VerificationError(
            f"schemaVersion must be 1.1.0, got {manifest['schemaVersion']!r}"
        )
    if manifest["noGroundTruth"] is not True:
        raise VerificationError("noGroundTruth must be true")
    if manifest["noPersonalData"] is not True:
        raise VerificationError("noPersonalData must be true")
    _reject_geometry_and_personal(manifest)

    if manifest["storage"]["pdfsInRepository"] is not False:
        raise VerificationError("storage.pdfsInRepository must be false")
    if list(manifest_path.parent.rglob("*.pdf")):
        raise VerificationError(
            "PDF files must not be committed inside the manifest directory"
        )

    corpus_root = corpus_dir.resolve()
    verified = [
        _verify_entry_file(entry, corpus_root) for entry in manifest["entries"]
    ]
    derived = _verify_summary_and_splits(manifest)

    if len(verified) < minimum_forms:
        raise VerificationError(
            f"only {len(verified)} forms, mission minimum is {minimum_forms}"
        )
    family_count = len(derived["familyCounts"])
    if family_count < minimum_families:
        raise VerificationError(
            f"only {family_count} families, mission minimum is {minimum_families}"
        )
    if manifest["summary"]["minimumsMet"] is not True:
        raise VerificationError("summary.minimumsMet must be true")

    freeze = manifest["freeze"]
    clearances = {entry["terms"]["clearance"] for entry in manifest["entries"]}
    if freeze["status"] == "frozen" and clearances != {"cleared"}:
        raise VerificationError(
            "freeze.status is frozen but rights clearance is not cleared"
        )

    return {
        "status": "PASS",
        "manifest": str(manifest_path),
        "schemaVersion": manifest["schemaVersion"],
        "corpusVersion": manifest["corpusVersion"],
        "forms": len(verified),
        "families": family_count,
        "pages": sum(item["pageCount"] for item in verified),
        "splitCounts": derived["splitCounts"],
        "familyCounts": derived["familyCounts"],
        "verifiedSha256": len(verified),
        "verifiedPageCounts": len(verified),
        "verifiedAcroForm": len(verified),
        "verifiedGeometry": len(verified),
        "verifiedProvenance": len(verified),
        "verifiedTextLayer": len(verified),
        "textLayerPersonalDataMatches": sum(
            item["textLayerPersonalData"] for item in verified
        ),
        "filledWidgetValues": sum(
            item["filledWidgetValues"] for item in verified
        ),
        "minimumsMet": True,
        "freezeStatus": freeze["status"],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--schema", type=Path, default=SCHEMA_PATH)
    parser.add_argument(
        "--corpus-dir",
        type=Path,
        default=(
            Path(os.environ["FEX_DE_CORPUS_DIR"])
            if os.environ.get("FEX_DE_CORPUS_DIR")
            else None
        ),
        help="host-local PDF root (default: $FEX_DE_CORPUS_DIR)",
    )
    parser.add_argument(
        "--minimum-forms", type=int, default=DEFAULT_MIN_FORMS
    )
    parser.add_argument(
        "--minimum-families", type=int, default=DEFAULT_MIN_FAMILIES
    )
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    if args.corpus_dir is None:
        parser.error("--corpus-dir or FEX_DE_CORPUS_DIR is required")
    try:
        report = verify_manifest(
            args.manifest,
            args.corpus_dir,
            schema_path=args.schema,
            minimum_forms=args.minimum_forms,
            minimum_families=args.minimum_families,
        )
    except ToolUnavailable as error:
        print(f"UNAVAILABLE: {error}", file=sys.stderr)
        return 2
    except VerificationError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(report, indent=1, sort_keys=True, ensure_ascii=False))
    else:
        print(
            "PASS: FEX-DE corpus manifest "
            f"{report['corpusVersion']} (schema {report['schemaVersion']})"
        )
        print(
            f"  forms={report['forms']} families={report['families']} "
            f"pages={report['pages']} filled-values="
            f"{report['filledWidgetValues']}"
        )
        print(
            "  splits="
            + " ".join(
                f"{name}:{report['splitCounts'][name]}" for name in SPLITS
            )
        )
        print(
            "  sha256/page/acroform verified="
            f"{report['verifiedSha256']}/"
            f"{report['verifiedPageCounts']}/"
            f"{report['verifiedAcroForm']}"
        )
        print(
            "  geometry/provenance/text-layer verified="
            f"{report['verifiedGeometry']}/"
            f"{report['verifiedProvenance']}/"
            f"{report['verifiedTextLayer']} "
            f"text-personal-data={report['textLayerPersonalDataMatches']}"
        )
        print(f"  freeze={report['freezeStatus']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
