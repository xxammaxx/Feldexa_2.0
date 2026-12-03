#!/usr/bin/env python3
"""Validate the FEX-DE source catalog and rule catalog (stdlib only).

The normative contract is
``specs/001-scanned-form-workflow/contracts/fex-de-standard.md``. The JSON
Schema files in ``tools/evaluation/fex_de/schema/`` describe the structure;
this module performs the cross-field checks that JSON Schema cannot express
without a JSON-Schema library:

* every rule references an existing source and the exact source version;
* a rule's authority level matches its source;
* ``verified_source`` requires inspected full text;
* ``verified_secondary`` requires corroborating sources and a non-blocked
  primary source;
* ``derived_verified`` names its inputs;
* ``corpus_validated`` names a corpus version;
* hypotheses never hard-gate and stay below the evidence-weight ceiling;
* blocked sources never back a verified rule;
* numeric tolerances are ordered and string-valued rules have null
  tolerances;
* rule and source identifiers are unique.

Usage:
  python3 tools/evaluation/fex_de/validate_fex_de.py
  python3 tools/evaluation/fex_de/validate_fex_de.py --sources <path> --rules <path>

Exit codes:
  0  catalogs valid
  1  validation errors
  2  usage or unreadable/invalid JSON
"""

from __future__ import annotations

import argparse
import datetime as _dt
import json
import re
import sys
from pathlib import Path

AUTHORITY_LEVELS = {
    "LEGALLY_BINDING",
    "TECHNICAL_STANDARD",
    "ADMINISTRATIVE_GUIDELINE",
    "EMPIRICAL_MEASUREMENT",
    "ENGINEERING_HYPOTHESIS",
}
ACCESS_STATUSES = {"full_text", "metadata_only", "abstract_only", "blocked", "internal"}
VALIDITY_STATUSES = {"current", "withdrawn", "superseded", "draft", "rolling", "unknown"}
VERIFIED_STATUSES = {
    "verified_source",
    "verified_secondary",
    "derived_verified",
    "corpus_validated",
}
ALL_RULE_STATUSES = VERIFIED_STATUSES | {"hypothesis", "rejected"}
SCOPES = {
    "page",
    "field",
    "label",
    "checkbox",
    "text",
    "document",
    "form",
    "scan",
    "ui",
    "export",
}
HARD_GATE_KINDS = {"structural_invariant", "numeric_threshold"}

SOURCE_ID_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
RULE_ID_RE = re.compile(r"^fex-de\.[a-z0-9]+(\.[a-z0-9-]+)+$")
HYPOTHESIS_ID_RE = re.compile(r"^fex-de\.hypothesis\..+$")
DATE_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
SLICE_RE = re.compile(r"^[0-9]{2}$")

REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
DEFAULT_SOURCES = (
    REPOSITORY_ROOT
    / "specs/001-scanned-form-workflow/research/fex-de/sources.json"
)
DEFAULT_RULES = (
    REPOSITORY_ROOT
    / "specs/001-scanned-form-workflow/research/fex-de/rules.json"
)

SOURCE_KEYS = {
    "sourceId",
    "title",
    "shortTitle",
    "publisher",
    "documentType",
    "edition",
    "version",
    "validity",
    "scope",
    "authorityLevel",
    "jurisdiction",
    "language",
    "location",
    "relevance",
    "access",
    "legalEffect",
    "corroboratingSources",
    "notes",
}
SOURCE_REQUIRED = SOURCE_KEYS - {"corroboratingSources"}

RULE_KEYS = {
    "ruleId",
    "sourceId",
    "sourceVersion",
    "sourceLocation",
    "authorityLevel",
    "applicability",
    "unit",
    "nominalValue",
    "lowerTolerance",
    "upperTolerance",
    "evidenceWeight",
    "validationStatus",
    "corpusVersion",
    "hardGate",
    "hardGateKind",
    "derivedFrom",
    "corroboratingSources",
    "rationale",
}
RULE_REQUIRED = RULE_KEYS - {
    "derivedFrom",
    "corroboratingSources",
    "hardGateKind",
}


class CatalogError(Exception):
    """Raised when a catalog file cannot be read or parsed."""


def _error(errors: list[str], path: str, message: str) -> None:
    errors.append(f"{path}: {message}")


def _check_keys(
    value: object,
    path: str,
    allowed: set[str],
    required: set[str],
    errors: list[str],
) -> bool:
    if not isinstance(value, dict):
        _error(errors, path, "must be an object")
        return False
    missing = sorted(required - set(value))
    for key in missing:
        _error(errors, f"{path}.{key}", "required field is missing")
    for key in sorted(set(value) - allowed):
        _error(errors, f"{path}.{key}", "unknown field")
    return True


def _check_string(
    value: object, path: str, errors: list[str], *, allow_empty: bool = False
) -> bool:
    if not isinstance(value, str):
        _error(errors, path, "must be a string")
        return False
    if not allow_empty and not value.strip():
        _error(errors, path, "must not be empty")
        return False
    return True


def _check_nullable_string(
    value: object, path: str, errors: list[str]
) -> bool:
    if value is None:
        return True
    return _check_string(value, path, errors)


def _check_date(value: object, path: str, errors: list[str]) -> bool:
    if not isinstance(value, str) or not DATE_RE.fullmatch(value):
        _error(errors, path, "must be a YYYY-MM-DD date")
        return False
    try:
        _dt.date.fromisoformat(value)
    except ValueError:
        _error(errors, path, "is not a real calendar date")
        return False
    return True


def _is_number(value: object) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _is_enum(value: object, allowed: set[str]) -> bool:
    return isinstance(value, str) and value in allowed


def _check_string_list(
    value: object, path: str, errors: list[str], *, min_items: int = 0
) -> bool:
    if not isinstance(value, list):
        _error(errors, path, "must be an array")
        return False
    if len(value) < min_items:
        _error(errors, path, f"must contain at least {min_items} item(s)")
    for index, item in enumerate(value):
        if not isinstance(item, str) or not item.strip():
            _error(errors, f"{path}[{index}]", "must be a non-empty string")
    return True


def validate_sources(catalog: object) -> list[str]:
    """Return all source-catalog validation errors (empty means valid)."""
    errors: list[str] = []
    if not _check_keys(
        catalog,
        "sources.json",
        {"schemaVersion", "catalogId", "generatedAt", "accessDate", "sources"},
        {"schemaVersion", "catalogId", "generatedAt", "accessDate", "sources"},
        errors,
    ):
        return errors

    assert isinstance(catalog, dict)
    version = catalog.get("schemaVersion")
    if not isinstance(version, str) or not VERSION_RE.fullmatch(version):
        _error(errors, "sources.json.schemaVersion", "must be MAJOR.MINOR.PATCH")
    if catalog.get("catalogId") != "fex-de-sources":
        _error(errors, "sources.json.catalogId", "must be 'fex-de-sources'")
    _check_date(catalog.get("generatedAt"), "sources.json.generatedAt", errors)
    _check_date(catalog.get("accessDate"), "sources.json.accessDate", errors)

    sources = catalog.get("sources")
    if not isinstance(sources, list):
        _error(errors, "sources.json.sources", "must be an array")
        return errors
    if not sources:
        _error(errors, "sources.json.sources", "must not be empty")

    seen: set[str] = set()
    for index, source in enumerate(sources):
        path = f"sources.json.sources[{index}]"
        if not _check_keys(source, path, SOURCE_KEYS, SOURCE_REQUIRED, errors):
            continue
        assert isinstance(source, dict)

        source_id = source.get("sourceId")
        if not isinstance(source_id, str) or not SOURCE_ID_RE.fullmatch(source_id):
            _error(errors, f"{path}.sourceId", "must match ^[a-z0-9]+(-[a-z0-9]+)*$")
        elif source_id in seen:
            _error(errors, f"{path}.sourceId", f"duplicate source id '{source_id}'")
        else:
            seen.add(source_id)

        for field in (
            "title",
            "shortTitle",
            "publisher",
            "documentType",
            "edition",
            "version",
            "scope",
            "jurisdiction",
            "language",
            "legalEffect",
        ):
            _check_string(source.get(field), f"{path}.{field}", errors)
        if not isinstance(source.get("notes"), str):
            _error(errors, f"{path}.notes", "must be a string")

        authority = source.get("authorityLevel")
        if not _is_enum(authority, AUTHORITY_LEVELS):
            _error(
                errors,
                f"{path}.authorityLevel",
                f"must be one of {sorted(AUTHORITY_LEVELS)}",
            )

        validity = source.get("validity")
        vpath = f"{path}.validity"
        if _check_keys(
            validity,
            vpath,
            {"status", "validFrom", "validTo", "lastConfirmed", "supersedes", "supersededBy"},
            {"status", "validFrom", "validTo", "lastConfirmed", "supersedes", "supersededBy"},
            errors,
        ):
            assert isinstance(validity, dict)
            if not _is_enum(validity.get("status"), VALIDITY_STATUSES):
                _error(
                    errors,
                    f"{vpath}.status",
                    f"must be one of {sorted(VALIDITY_STATUSES)}",
                )
            for field in ("validFrom", "validTo", "lastConfirmed", "supersededBy"):
                _check_nullable_string(validity.get(field), f"{vpath}.{field}", errors)
            _check_string_list(validity.get("supersedes"), f"{vpath}.supersedes", errors)

        location = source.get("location")
        lpath = f"{path}.location"
        if _check_keys(
            location,
            lpath,
            {"url", "section", "accessedAt", "accessStatus"},
            {"url", "section", "accessedAt", "accessStatus"},
            errors,
        ):
            assert isinstance(location, dict)
            _check_string(location.get("url"), f"{lpath}.url", errors)
            url = location.get("url")
            if isinstance(url, str) and not (
                url.startswith("https://")
                or url.startswith("http://")
                or url.startswith("internal://")
            ):
                _error(errors, f"{lpath}.url", "must use http(s):// or internal://")
            _check_nullable_string(location.get("section"), f"{lpath}.section", errors)
            _check_date(location.get("accessedAt"), f"{lpath}.accessedAt", errors)
            if not _is_enum(location.get("accessStatus"), ACCESS_STATUSES):
                _error(
                    errors,
                    f"{lpath}.accessStatus",
                    f"must be one of {sorted(ACCESS_STATUSES)}",
                )

        relevance = source.get("relevance")
        rpath = f"{path}.relevance"
        if _check_keys(
            relevance,
            rpath,
            {"summary", "slices"},
            {"summary", "slices"},
            errors,
        ):
            assert isinstance(relevance, dict)
            _check_string(relevance.get("summary"), f"{rpath}.summary", errors)
            slices = relevance.get("slices")
            if _check_string_list(slices, f"{rpath}.slices", errors, min_items=1):
                assert isinstance(slices, list)
                for slice_index, slice_value in enumerate(slices):
                    if not isinstance(slice_value, str) or not SLICE_RE.fullmatch(
                        slice_value
                    ):
                        _error(
                            errors,
                            f"{rpath}.slices[{slice_index}]",
                            "must be a two-digit slice id",
                        )

        access = source.get("access")
        apath = f"{path}.access"
        if _check_keys(
            access,
            apath,
            {"status", "method", "fullTextInspected", "note"},
            {"status", "method", "fullTextInspected", "note"},
            errors,
        ):
            assert isinstance(access, dict)
            status = access.get("status")
            if not _is_enum(status, ACCESS_STATUSES):
                _error(
                    errors,
                    f"{apath}.status",
                    f"must be one of {sorted(ACCESS_STATUSES)}",
                )
            _check_string(access.get("method"), f"{apath}.method", errors)
            inspected = access.get("fullTextInspected")
            if not isinstance(inspected, bool):
                _error(errors, f"{apath}.fullTextInspected", "must be a boolean")
            _check_string(access.get("note"), f"{apath}.note", errors)
            if status == "full_text" and inspected is not True:
                _error(
                    errors,
                    f"{apath}.fullTextInspected",
                    "must be true when access.status is full_text",
                )
            if status == "blocked" and inspected is not False:
                _error(
                    errors,
                    f"{apath}.fullTextInspected",
                    "must be false when access.status is blocked",
                )
            if _is_enum(status, {"metadata_only", "abstract_only"}) and inspected is not False:
                _error(
                    errors,
                    f"{apath}.fullTextInspected",
                    "must be false when access.status is metadata_only or abstract_only",
                )
            if (
                isinstance(location, dict)
                and isinstance(location.get("accessStatus"), str)
                and status != location.get("accessStatus")
            ):
                _error(
                    errors,
                    f"{apath}.status",
                    "must equal location.accessStatus",
                )

        corroborating = source.get("corroboratingSources")
        if corroborating is not None:
            cpath = f"{path}.corroboratingSources"
            if not isinstance(corroborating, list):
                _error(errors, cpath, "must be an array")
            else:
                for cindex, item in enumerate(corroborating):
                    ipath = f"{cpath}[{cindex}]"
                    if _check_keys(
                        item,
                        ipath,
                        {"title", "url", "accessedAt", "note"},
                        {"title", "url", "accessedAt", "note"},
                        errors,
                    ):
                        assert isinstance(item, dict)
                        _check_string(item.get("title"), f"{ipath}.title", errors)
                        _check_string(item.get("url"), f"{ipath}.url", errors)
                        _check_date(item.get("accessedAt"), f"{ipath}.accessedAt", errors)
                        _check_string(item.get("note"), f"{ipath}.note", errors)

    return errors


def _validate_rule_shape(
    rule: object,
    path: str,
    errors: list[str],
) -> None:
    if not _check_keys(rule, path, RULE_KEYS, RULE_REQUIRED, errors):
        return
    assert isinstance(rule, dict)

    rule_id = rule.get("ruleId")
    if not isinstance(rule_id, str) or not RULE_ID_RE.fullmatch(rule_id):
        _error(
            errors,
            f"{path}.ruleId",
            "must match ^fex-de\\.[a-z0-9]+(\\.[a-z0-9-]+)+$",
        )
    source_id = rule.get("sourceId")
    if not isinstance(source_id, str) or not SOURCE_ID_RE.fullmatch(source_id):
        _error(errors, f"{path}.sourceId", "must be a valid source id")
    _check_string(rule.get("sourceVersion"), f"{path}.sourceVersion", errors)
    _check_string(rule.get("sourceLocation"), f"{path}.sourceLocation", errors)
    _check_string(rule.get("unit"), f"{path}.unit", errors)

    if not _is_enum(rule.get("authorityLevel"), AUTHORITY_LEVELS):
        _error(
            errors,
            f"{path}.authorityLevel",
            f"must be one of {sorted(AUTHORITY_LEVELS)}",
        )
    if not _is_enum(rule.get("validationStatus"), ALL_RULE_STATUSES):
        _error(
            errors,
            f"{path}.validationStatus",
            f"must be one of {sorted(ALL_RULE_STATUSES)}",
        )
    if not isinstance(rule.get("hardGate"), bool):
        _error(errors, f"{path}.hardGate", "must be a boolean")

    hard_gate_kind = rule.get("hardGateKind")
    if hard_gate_kind is not None:
        if not _is_enum(hard_gate_kind, HARD_GATE_KINDS):
            _error(
                errors,
                f"{path}.hardGateKind",
                f"must be one of {sorted(HARD_GATE_KINDS)}",
            )
        if rule.get("hardGate") is not True:
            _error(
                errors,
                f"{path}.hardGateKind",
                "is only allowed when hardGate is true",
            )
    elif rule.get("hardGate") is True:
        _error(
            errors,
            f"{path}.hardGateKind",
            "is required when hardGate is true",
        )

    evidence = rule.get("evidenceWeight")
    if not _is_number(evidence) or not 0 <= float(evidence) <= 1:
        _error(errors, f"{path}.evidenceWeight", "must be a number between 0 and 1")

    applicability = rule.get("applicability")
    apath = f"{path}.applicability"
    if _check_keys(
        applicability,
        apath,
        {"scope", "pageFormats", "orientation", "jurisdiction", "conditions"},
        {"scope"},
        errors,
    ):
        assert isinstance(applicability, dict)
        if not _is_enum(applicability.get("scope"), SCOPES):
            _error(
                errors,
                f"{apath}.scope",
                f"must be one of {sorted(SCOPES)}",
            )
        if "pageFormats" in applicability:
            _check_string_list(
                applicability.get("pageFormats"), f"{apath}.pageFormats", errors
            )
        if "orientation" in applicability:
            orientation = applicability.get("orientation")
            if _check_string_list(orientation, f"{apath}.orientation", errors):
                assert isinstance(orientation, list)
                for oindex, value in enumerate(orientation):
                    if not _is_enum(value, {"portrait", "landscape"}):
                        _error(
                            errors,
                            f"{apath}.orientation[{oindex}]",
                            "must be 'portrait' or 'landscape'",
                        )
        if "jurisdiction" in applicability:
            _check_string(
                applicability.get("jurisdiction"),
                f"{apath}.jurisdiction",
                errors,
            )
        if "conditions" in applicability:
            _check_string(
                applicability.get("conditions"),
                f"{apath}.conditions",
                errors,
                allow_empty=True,
            )

    nominal = rule.get("nominalValue")
    lower = rule.get("lowerTolerance")
    upper = rule.get("upperTolerance")
    if nominal is None:
        _error(
            errors,
            f"{path}.nominalValue",
            "must not be null; use a string marker for non-numeric rules",
        )
    elif _is_number(nominal):
        for field, value in (("lowerTolerance", lower), ("upperTolerance", upper)):
            if value is not None and not _is_number(value):
                _error(errors, f"{path}.{field}", "must be a number or null")
        if _is_number(lower) and _is_number(upper) and float(lower) > float(upper):
            _error(
                errors,
                f"{path}.lowerTolerance",
                "must not exceed upperTolerance",
            )
        if _is_number(lower) and float(lower) > 0:
            _error(
                errors,
                f"{path}.lowerTolerance",
                "must be <= 0 for a two-sided tolerance",
            )
        if _is_number(upper) and float(upper) < 0:
            _error(
                errors,
                f"{path}.upperTolerance",
                "must be >= 0 for a two-sided tolerance",
            )
    elif isinstance(nominal, str):
        if not nominal.strip():
            _error(errors, f"{path}.nominalValue", "must not be empty")
        if lower is not None or upper is not None:
            _error(
                errors,
                f"{path}.lowerTolerance",
                "must be null when nominalValue is a string",
            )
    else:
        _error(
            errors,
            f"{path}.nominalValue",
            "must be a number, a non-empty string, or null",
        )

    if "derivedFrom" in rule:
        _check_string_list(rule.get("derivedFrom"), f"{path}.derivedFrom", errors)
    if "corroboratingSources" in rule:
        _check_string_list(
            rule.get("corroboratingSources"),
            f"{path}.corroboratingSources",
            errors,
        )
    if "rationale" in rule:
        _check_string(rule.get("rationale"), f"{path}.rationale", errors)

    corpus_version = rule.get("corpusVersion")
    _check_nullable_string(corpus_version, f"{path}.corpusVersion", errors)


def _validate_rule_references(
    rule: dict,
    path: str,
    source: dict,
    sources: dict[str, dict],
    errors: list[str],
) -> None:
    if not isinstance(source, dict):
        return

    source_id = rule.get("sourceId")
    source_version = source.get("version")
    rule_version = rule.get("sourceVersion")
    if rule_version != source_version:
        _error(
            errors,
            f"{path}.sourceVersion",
            f"'{rule_version}' must equal source.version "
            f"'{source_version}' for '{source_id}'",
        )

    source_authority = source.get("authorityLevel")
    rule_authority = rule.get("authorityLevel")
    if rule_authority != source_authority:
        _error(
            errors,
            f"{path}.authorityLevel",
            f"'{rule_authority}' must equal the source authority "
            f"'{source_authority}'",
        )

    location = rule.get("sourceLocation")
    if isinstance(location, str) and location.strip().lower() == "not_inspected":
        _error(
            errors,
            f"{path}.sourceLocation",
            "must identify an inspected location, not 'not_inspected'",
        )

    access = source.get("access")
    if not isinstance(access, dict):
        access = {}
    access_status = access.get("status")
    access_inspected = access.get("fullTextInspected")
    status = rule.get("validationStatus")

    if access_status == "blocked":
        _error(
            errors,
            f"{path}.sourceId",
            f"blocked source '{source_id}' cannot back a rule",
        )
    if status == "verified_source" and not (
        access_status == "full_text" and access_inspected is True
    ):
        _error(
            errors,
            f"{path}.validationStatus",
            "verified_source requires an inspected full-text source",
        )
    if status == "verified_secondary":
        if not _is_enum(
            access_status, {"full_text", "metadata_only", "abstract_only"}
        ):
            _error(
                errors,
                f"{path}.validationStatus",
                "verified_secondary requires a readable primary source",
            )
        corroborating = rule.get("corroboratingSources")
        if not isinstance(corroborating, list) or not corroborating:
            _error(
                errors,
                f"{path}.corroboratingSources",
                "verified_secondary requires at least one corroborating source",
            )
    if status == "derived_verified":
        derived = rule.get("derivedFrom")
        if not isinstance(derived, list) or not derived:
            _error(
                errors,
                f"{path}.derivedFrom",
                "derived_verified requires at least one input source",
            )
        else:
            for dependency in derived:
                if isinstance(dependency, str) and dependency not in sources:
                    _error(
                        errors,
                        f"{path}.derivedFrom",
                        f"references unknown input source '{dependency}'",
                    )
    if status == "corpus_validated":
        corpus_version = rule.get("corpusVersion")
        if not isinstance(corpus_version, str) or not corpus_version.strip():
            _error(
                errors,
                f"{path}.corpusVersion",
                "corpus_validated requires a non-null corpusVersion",
            )
    elif rule.get("corpusVersion") is not None:
        _error(
            errors,
            f"{path}.corpusVersion",
            "must be null unless validationStatus is corpus_validated",
        )

    if rule.get("hardGate") is True:
        if not _is_enum(status, {"verified_source", "corpus_validated"}):
            _error(
                errors,
                f"{path}.hardGate",
                "hardGate is only allowed for verified_source or corpus_validated rules",
            )
        if not (
            access_status == "full_text" and access_inspected is True
        ):
            _error(
                errors,
                f"{path}.hardGate",
                "hardGate requires an inspected full-text source",
            )
        if rule.get("hardGateKind") == "numeric_threshold":
            if not (
                _is_number(rule.get("nominalValue"))
                and _is_number(rule.get("lowerTolerance"))
                and _is_number(rule.get("upperTolerance"))
            ):
                _error(
                    errors,
                    f"{path}.hardGateKind",
                    "numeric_threshold hard gates require numeric nominalValue "
                    "and numeric lower/upper tolerances",
                )


def validate_rules(catalog: object, sources: dict[str, dict]) -> list[str]:
    """Return all rule-catalog validation errors (empty means valid)."""
    errors: list[str] = []
    if not _check_keys(
        catalog,
        "rules.json",
        {
            "schemaVersion",
            "catalogId",
            "generatedAt",
            "ruleSetVersion",
            "rules",
            "hypotheses",
        },
        {
            "schemaVersion",
            "catalogId",
            "generatedAt",
            "ruleSetVersion",
            "rules",
            "hypotheses",
        },
        errors,
    ):
        return errors

    assert isinstance(catalog, dict)
    version = catalog.get("schemaVersion")
    if not isinstance(version, str) or not VERSION_RE.fullmatch(version):
        _error(errors, "rules.json.schemaVersion", "must be MAJOR.MINOR.PATCH")
    rule_set_version = catalog.get("ruleSetVersion")
    if not isinstance(rule_set_version, str) or not VERSION_RE.fullmatch(
        rule_set_version
    ):
        _error(errors, "rules.json.ruleSetVersion", "must be MAJOR.MINOR.PATCH")
    if catalog.get("catalogId") != "fex-de-rules":
        _error(errors, "rules.json.catalogId", "must be 'fex-de-rules'")
    _check_date(catalog.get("generatedAt"), "rules.json.generatedAt", errors)

    seen: set[str] = set()
    for section, expected in (("rules", "verified"), ("hypotheses", "hypothesis")):
        entries = catalog.get(section)
        if not isinstance(entries, list):
            _error(errors, f"rules.json.{section}", "must be an array")
            continue
        for index, rule in enumerate(entries):
            path = f"rules.json.{section}[{index}]"
            _validate_rule_shape(rule, path, errors)
            if not isinstance(rule, dict):
                continue
            rule_id = rule.get("ruleId")
            if isinstance(rule_id, str):
                if rule_id in seen:
                    _error(errors, f"{path}.ruleId", f"duplicate rule id '{rule_id}'")
                else:
                    seen.add(rule_id)

            if not RULE_REQUIRED.issubset(rule):
                continue

            source_id = rule.get("sourceId")
            source = sources.get(source_id) if isinstance(source_id, str) else None
            if source is None:
                _error(
                    errors,
                    f"{path}.sourceId",
                    f"references unknown source '{source_id}'",
                )
                continue
            _validate_rule_references(rule, path, source, sources, errors)

            if expected == "verified":
                if isinstance(rule_id, str) and rule_id.startswith(
                    "fex-de.hypothesis."
                ):
                    _error(
                        errors,
                        f"{path}.ruleId",
                        "hypothesis ids must be in the hypotheses array",
                    )
                if not _is_enum(rule.get("validationStatus"), VERIFIED_STATUSES):
                    _error(
                        errors,
                        f"{path}.validationStatus",
                        "rules array only accepts verified statuses",
                    )
            else:
                if not isinstance(rule_id, str) or not HYPOTHESIS_ID_RE.fullmatch(
                    rule_id
                ):
                    _error(
                        errors,
                        f"{path}.ruleId",
                        "hypothesis rule ids must start with 'fex-de.hypothesis.'",
                    )
                if rule.get("authorityLevel") != "ENGINEERING_HYPOTHESIS":
                    _error(
                        errors,
                        f"{path}.authorityLevel",
                        "hypotheses must use ENGINEERING_HYPOTHESIS",
                    )
                if rule.get("validationStatus") != "hypothesis":
                    _error(
                        errors,
                        f"{path}.validationStatus",
                        "hypotheses must use validationStatus 'hypothesis'",
                    )
                if rule.get("hardGate") is not False:
                    _error(
                        errors,
                        f"{path}.hardGate",
                        "hypotheses must never be hard gates",
                    )
                evidence = rule.get("evidenceWeight")
                if _is_number(evidence) and float(evidence) > 0.35:
                    _error(
                        errors,
                        f"{path}.evidenceWeight",
                        "hypothesis evidenceWeight must be <= 0.35",
                    )
                if rule.get("corpusVersion") is not None:
                    _error(
                        errors,
                        f"{path}.corpusVersion",
                        "hypotheses must not claim a corpus version",
                    )

    return errors


def load_catalog(path: Path) -> object:
    try:
        with path.open("r", encoding="utf-8") as handle:
            return json.load(handle)
    except OSError as exc:
        raise CatalogError(f"cannot read {path}: {exc}") from exc
    except json.JSONDecodeError as exc:
        raise CatalogError(f"invalid JSON in {path}: {exc}") from exc


def validate_catalogs(sources_path: Path, rules_path: Path) -> tuple[list[str], int, int]:
    sources_catalog = load_catalog(sources_path)
    rules_catalog = load_catalog(rules_path)
    errors = validate_sources(sources_catalog)
    sources_list = (
        sources_catalog.get("sources", []) if isinstance(sources_catalog, dict) else []
    )
    sources_by_id = {
        source["sourceId"]: source
        for source in sources_list
        if isinstance(source, dict) and isinstance(source.get("sourceId"), str)
    }
    errors.extend(validate_rules(rules_catalog, sources_by_id))
    rule_count = 0
    hypothesis_count = 0
    if isinstance(rules_catalog, dict):
        rules = rules_catalog.get("rules")
        hypotheses = rules_catalog.get("hypotheses")
        if isinstance(rules, list):
            rule_count = len(rules)
        if isinstance(hypotheses, list):
            hypothesis_count = len(hypotheses)
    return errors, len(sources_list), rule_count + hypothesis_count


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate the FEX-DE sources and rules catalogs."
    )
    parser.add_argument(
        "--sources",
        type=Path,
        default=DEFAULT_SOURCES,
        help="path to sources.json",
    )
    parser.add_argument(
        "--rules",
        type=Path,
        default=DEFAULT_RULES,
        help="path to rules.json",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    try:
        errors, source_count, rule_count = validate_catalogs(
            args.sources, args.rules
        )
    except CatalogError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    except (TypeError, ValueError, KeyError) as exc:
        print(f"ERROR: malformed catalog: {exc}", file=sys.stderr)
        return 1

    if errors:
        print(f"FEX-DE catalog validation FAILED ({len(errors)} error(s))", file=sys.stderr)
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1

    print("FEX-DE catalog validation")
    print(f"sources: {source_count}")
    print(f"rules: {rule_count}")
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
