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
ENGINE_NAME = "recognition-optimizer-assignment"
ENGINE_VERSION = "1"

_STATUSES = ("assigned", "ambiguous", "unresolved")


def _score(cost: float | None) -> float:
    """Numeric confidence in [0, 1]; an unresolved field carries no score."""
    if cost is None:
        return 0.0
    return round(max(0.0, min(1.0, 1.0 - cost)), 4)


def _assignment_id(field_id: str, slot: int | None) -> str:
    """Stable row id: one assignment per field, a shared observation may recur."""
    return f"{field_id}:{0 if slot is None else int(slot)}"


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
    engine: dict[str, str] | None = None,
) -> dict[str, Any]:
    """Build the Benchmark-B payload; sorted by field id for stable bytes.

    A shared caption (column header or same-row group header) may be the
    observation for several fields, so ``observationId`` is not unique. The
    unique row key is ``assignmentId``; ``fieldId`` stays unique as well.
    """
    engine = dict(engine or {"name": ENGINE_NAME, "version": ENGINE_VERSION})
    assignments: list[dict[str, Any]] = []
    for page in result.pages:
        for assignment in page.assignments:
            status = assignment.status if assignment.status in _STATUSES else "unresolved"
            claimed = status == "assigned" and assignment.label is not None
            evidence = _evidence(assignment)
            assignments.append(
                {
                    "assignmentId": _assignment_id(
                        assignment.field_id, evidence.get("slotIndex")),
                    "observationId": assignment.observation_id,
                    "fieldId": assignment.field_id,
                    "labelText": assignment.label if claimed else None,
                    "status": status,
                    "score": _score(assignment.cost),
                    "evidence": evidence,
                }
            )
    assignments.sort(key=lambda item: item["fieldId"])
    return {
        "schemaVersion": SCHEMA_VERSION,
        "kind": KIND,
        "engine": engine,
        "formId": form_id,
        "sourceSha256": source_sha256,
        "textSource": result.text_source,
        "assignments": assignments,
    }


def validate_output(payload: dict[str, Any], field_ids: Iterable[str]) -> list[str]:
    """Return contract violations; an empty list means the export is valid."""
    problems: list[str] = []
    if payload.get("schemaVersion") != SCHEMA_VERSION:
        problems.append("schemaVersion")
    if payload.get("kind") != KIND:
        problems.append("kind")
    engine = payload.get("engine")
    if not isinstance(engine, dict) or not engine.get("name") or not engine.get("version"):
        problems.append("engine")
    if not payload.get("formId"):
        problems.append("formId")
    if payload.get("textSource") is not None and not isinstance(payload.get("textSource"), str):
        problems.append("textSource")
    sha = str(payload.get("sourceSha256") or "")
    if len(sha) != 64 or any(char not in "0123456789abcdef" for char in sha):
        problems.append("sourceSha256")
    allowed = set(field_ids)
    seen_fields: set[str] = set()
    seen_assignments: set[str] = set()
    for item in payload.get("assignments", []):
        field_id = item.get("fieldId")
        if field_id not in allowed:
            problems.append(f"unknownField:{field_id}")
        if field_id in seen_fields:
            problems.append(f"duplicateField:{field_id}")
        seen_fields.add(field_id)
        assignment_id = item.get("assignmentId")
        if assignment_id is not None:
            if assignment_id in seen_assignments:
                problems.append(f"duplicateAssignment:{assignment_id}")
            seen_assignments.add(assignment_id)
        status = item.get("status")
        if status not in _STATUSES:
            problems.append(f"status:{field_id}")
        if status != "assigned" and item.get("labelText") is not None:
            problems.append(f"claimNotCleared:{field_id}")
        if status == "assigned" and not item.get("labelText"):
            problems.append(f"missingLabel:{field_id}")
        if item.get("observationId") is None and status == "assigned":
            problems.append(f"missingObservation:{field_id}")
        score = item.get("score")
        if isinstance(score, bool) or not isinstance(score, (int, float)):
            problems.append(f"score:{field_id}")
    return problems


def write_output(path, payload: dict[str, Any]) -> None:
    from pathlib import Path

    text = json.dumps(payload, indent=1, sort_keys=True, ensure_ascii=False) + "\n"
    Path(path).write_text(text, encoding="utf-8")
