"""Dataclasses for the global label-assignment reference."""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from ..schema import Box


@dataclass(frozen=True)
class TextObservation:
    """One printed text line on a page (text layer or OCR control)."""

    id: str
    page_index: int
    index: int
    text: str
    box: Box
    confidence: float = 1.0
    source: str = "text-layer"


@dataclass
class PairEvidence:
    """Geometric and structural evidence for one (line, field) pair."""

    relation: str
    gap: float
    horizontal_overlap: float
    vertical_overlap: float
    alignment: float
    far: bool = False
    rule_between: bool = False
    same_cell: bool = False
    column_header: bool = False
    other_column: bool = False
    value_like: bool = False
    heading_like: bool = False
    confidence: float = 1.0

    def as_dict(self) -> dict[str, Any]:
        return {
            "relation": self.relation,
            "gapPt": round(self.gap, 3),
            "horizontalOverlap": round(self.horizontal_overlap, 4),
            "verticalOverlap": round(self.vertical_overlap, 4),
            "alignment": round(self.alignment, 4),
            "far": self.far,
            "ruleBetween": self.rule_between,
            "sameCell": self.same_cell,
            "columnHeader": self.column_header,
            "otherColumn": self.other_column,
            "valueLike": self.value_like,
            "headingLike": self.heading_like,
            "confidence": round(self.confidence, 4),
        }


@dataclass
class PairCost:
    field_id: str
    observation_id: str
    cost: float
    evidence: PairEvidence
    terms: dict[str, float] = field(default_factory=dict)


@dataclass
class Assignment:
    """Final assignment of one field."""

    field_id: str
    page_index: int
    field_type: str
    box: Box
    status: str  # "assigned" | "ambiguous" | "unresolved"
    label: str | None = None
    canonical_label: str | None = None
    spans: list[dict[str, Any]] = field(default_factory=list)
    observation_id: str | None = None
    cost: float | None = None
    margin: float | None = None
    runner_up: dict[str, Any] | None = None
    shared_with: list[str] = field(default_factory=list)
    evidence: dict[str, Any] = field(default_factory=dict)

    def as_dict(self) -> dict[str, Any]:
        return {
            "fieldId": self.field_id,
            "pageIndex": self.page_index,
            "fieldType": self.field_type,
            "rect": {
                "x": round(self.box.x, 3),
                "y": round(self.box.y, 3),
                "width": round(self.box.width, 3),
                "height": round(self.box.height, 3),
            },
            "status": self.status,
            "label": self.label,
            "canonicalLabel": self.canonical_label,
            "spans": self.spans,
            "observationId": self.observation_id,
            "cost": None if self.cost is None else round(self.cost, 4),
            "margin": None if self.margin is None else round(self.margin, 4),
            "runnerUp": self.runner_up,
            "sharedWith": self.shared_with,
            "evidence": self.evidence,
        }


@dataclass
class PageAssignment:
    page_index: int
    assignments: list[Assignment]
    observations: int
    candidates: int
    shared_labels: int


@dataclass
class AssignmentResult:
    document_id: str
    text_source: str
    pages: list[PageAssignment]
    config: dict[str, Any]

    def as_dict(self) -> dict[str, Any]:
        return {
            "schemaVersion": 1,
            "kind": "recognition-optimizer-label-assignment",
            "documentId": self.document_id,
            "textSource": self.text_source,
            "config": self.config,
            "pages": [
                {
                    "pageIndex": page.page_index,
                    "observations": page.observations,
                    "candidatePairs": page.candidates,
                    "sharedLabels": page.shared_labels,
                    "assignments": [item.as_dict() for item in page.assignments],
                }
                for page in self.pages
            ],
        }
