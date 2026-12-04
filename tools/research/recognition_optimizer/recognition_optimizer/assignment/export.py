"""Benchmark-B assignment export (deterministic, one file per form).

The export is a *claim* document: only ``status == "assigned"`` carries a
label; ``unresolved`` and ``ambiguous`` assignments explicitly clear the label
claim. Field ids are the production run's suggestion ids, never GT ids.
"""
from __future__ import annotations

import json
from typing import Any, Iterable

from .model import AssignmentResult

SCHEMA_VERSION = 1
KIND = "rec-opt-assignment-output"
ENGINE = "recognition-optimizer-assignment/1"

_STATUSES = ("assigned", "ambiguous", "unresolved")


def _score(cost: float | None) -> float | None:
    if cost is None:
        return None
    return round(max(0.0, min(1.0, 1.0 - cost)), 4)


def _evidence(assignment) -> dict[str, Any]:
    evidence = assignment.evidence or {}
    pair = evidence.get("pair") or {}
    return {
        "blockId": evidence.get("blockId"),
        "lineCount": evidence.get("lineCount"),
        "capacity": evidence.get("capacity"),
        "slotIndex": evidence.get("slotIndex"),
        "relation": pair.get("relation"),
        "gapPt": pair.get("gapPt"),
        "horizontalOverlap": pair.get("horizontalOverlap"),
        "verticalOverlap": pair.get("verticalOverlap"),
        "alignment": pair.get("alignment"),
        "columnHeader": pair.get("columnHeader"),
        "sameCell": pair.get("sameCell"),
        "ruleBetween": pair.get("ruleBetween"),
        "cost": None if assignment.cost is None else round(assignment.cost, 4),
        "margin": None if assignment.margin is None else round(assignment.margin, 4),
        "decision": evidence.get("decision"),
    }


def assignment_output(
    result: AssignmentResult,
    *,
    form_id: str,
    source_sha256: str,
    engine: str = ENGINE,
) -> dict[str, Any]:
    """Build the Benchmark-B payload; sorted by field id for stable bytes."""
    assignments: list[dict[str, Any]] = []
    for page in result.pages:
        for assignment in page.assignments:
            status = assignment.status if assignment.status in _STATUSES else "unresolved"
            claimed = status == "assigned" and assignment.label is not None
            assignments.append(
                {
                    "observationId": assignment.observation_id,
                    "fieldId": assignment.field_id,
                    "labelText": assignment.label if claimed else None,
                    "status": status,
                    "score": _score(assignment.cost),
                    "evidence": _evidence(assignment),
                }
            )
    assignments.sort(key=lambda item: item["fieldId"])
    return {
        "schemaVersion": SCHEMA_VERSION,
        "kind": KIND,
        "engine": engine,
        "formId": form_id,
        "sourceSha256": source_sha256,
        "assignments": assignments,
    }


def validate_output(payload: dict[str, Any], field_ids: Iterable[str]) -> list[str]:
    """Return contract violations; an empty list means the export is valid."""
    problems: list[str] = []
    if payload.get("schemaVersion") != SCHEMA_VERSION:
        problems.append("schemaVersion")
    if payload.get("kind") != KIND:
        problems.append("kind")
    if not payload.get("formId"):
        problems.append("formId")
    sha = str(payload.get("sourceSha256") or "")
    if len(sha) != 64 or any(char not in "0123456789abcdef" for char in sha):
        problems.append("sourceSha256")
    allowed = set(field_ids)
    seen: set[str] = set()
    for item in payload.get("assignments", []):
        field_id = item.get("fieldId")
        if field_id not in allowed:
            problems.append(f"unknownField:{field_id}")
        if field_id in seen:
            problems.append(f"duplicateField:{field_id}")
        seen.add(field_id)
        status = item.get("status")
        if status not in _STATUSES:
            problems.append(f"status:{field_id}")
        if status != "assigned" and item.get("labelText") is not None:
            problems.append(f"claimNotCleared:{field_id}")
        if status == "assigned" and not item.get("labelText"):
            problems.append(f"missingLabel:{field_id}")
        if item.get("observationId") is None and status == "assigned":
            problems.append(f"missingObservation:{field_id}")
    return problems


def write_output(path, payload: dict[str, Any]) -> None:
    from pathlib import Path

    text = json.dumps(payload, indent=1, sort_keys=True, ensure_ascii=False) + "\n"
    Path(path).write_text(text, encoding="utf-8")
