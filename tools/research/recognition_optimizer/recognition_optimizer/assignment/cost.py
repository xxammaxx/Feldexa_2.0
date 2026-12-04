"""Pair costs for global label assignment.

Each (text line, field) pair is described by geometric evidence (relation,
distance, overlap, alignment), structural evidence (ruled cell, column header,
rule between the boxes), text shape (value-like, heading-like, length) and
measurement uncertainty. A documented linear model maps the evidence to one
cost in roughly [0, 1.2]; the solver minimises the sum over the page.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterable

from ..schema import Box, GtField
from .model import PairCost, PairEvidence, TextObservation
from .structure import PageStructure
from .text import (
    canonical_text,
    has_letters,
    is_heading_like,
    is_value_like,
    word_count,
)


@dataclass(frozen=True)
class CostWeights:
    """Global, form-independent weights of the cost model."""

    unresolved_penalty: float = 0.62
    gap: float = 0.28
    alignment: float = 0.10
    overlap: float = 0.12
    shape: float = 0.30
    structure: float = 0.20
    confidence: float = 0.18
    uncertainty: float = 0.18
    checkbox_with_option_above_penalty: float = 0.26
    header_capacity_cost: float = 0.55
    ambiguity_margin: float = 0.06
    ambiguous_cost: float = 0.54

    def as_dict(self) -> dict[str, float]:
        return {
            "unresolvedPenalty": self.unresolved_penalty,
            "gap": self.gap,
            "alignment": self.alignment,
            "overlap": self.overlap,
            "shape": self.shape,
            "structure": self.structure,
            "confidence": self.confidence,
            "uncertainty": self.uncertainty,
            "checkboxWithOptionAbovePenalty": self.checkbox_with_option_above_penalty,
            "headerCapacityCost": self.header_capacity_cost,
            "ambiguityMargin": self.ambiguity_margin,
            "ambiguousCost": self.ambiguous_cost,
        }


_RELATION_BASE: dict[tuple[str, str], float] = {
    ("right", "checkbox"): 0.10,
    ("left", "checkbox"): 0.12,
    ("above", "checkbox"): 0.40,
    ("group-header", "checkbox"): 0.46,
    ("below", "checkbox"): 0.34,
    ("inside", "checkbox"): 0.52,
    ("right", "text"): 0.26,
    ("left", "text"): 0.10,
    ("above", "text"): 0.14,
    ("group-header", "text"): 0.18,
    ("below", "text"): 0.22,
    ("inside", "text"): 0.50,
    ("right", "multiline"): 0.28,
    ("left", "multiline"): 0.12,
    ("above", "multiline"): 0.12,
    ("group-header", "multiline"): 0.16,
    ("below", "multiline"): 0.24,
    ("inside", "multiline"): 0.46,
}

_GAP_SCALE = {
    "right": lambda uh: max(10.0, 0.9 * uh),
    "left": lambda uh: max(10.0, 0.9 * uh),
    "above": lambda uh: max(18.0, 1.3 * uh),
    "group-header": lambda uh: max(18.0, 1.3 * uh),
    "below": lambda uh: max(10.0, 0.8 * uh),
    "inside": lambda uh: 1.0,
}


def _overlap(a0: float, a1: float, b0: float, b1: float) -> float:
    return max(0.0, min(a1, b1) - max(a0, b0))


def _above_alignment(unit: Box, box: Box) -> float:
    """Left-edge alignment, neutral when a header spans the whole field."""
    margin = 2.0
    contained = unit.x - margin <= box.x and box.x1 <= unit.x1 + margin
    if contained:
        return 0.0
    distance = min(abs(unit.x - box.x), abs(unit.x1 - box.x1))
    return distance / max(6.0, 0.35 * box.width)


def relation_evidence(
    observation: TextObservation,
    field: GtField,
    structure: PageStructure | None = None,
) -> PairEvidence | None:
    """Strongest admissible relation between one line and one field."""
    evidence = _relation_evidence_base(observation, field)
    if evidence is None and structure is not None:
        evidence = _structure_evidence(observation, field, structure)
    if evidence is not None and structure is not None:
        evidence = annotate_structure(evidence, observation, field, structure)
    return evidence


def _relation_evidence_base(
    observation: TextObservation,
    field: GtField,
) -> PairEvidence | None:
    unit = observation.box
    box = field.box
    uh = max(1.0, unit.height)
    fh = max(1.0, box.height)
    ox = _overlap(unit.x, unit.x1, box.x, box.x1)
    oy = _overlap(unit.y, unit.y1, box.y, box.y1)
    ox_ratio = ox / max(1.0, min(unit.width, box.width))
    oy_ratio = oy / max(1.0, min(uh, fh))
    same_row = oy_ratio >= 0.45

    if (
        unit.x >= box.x - 1.0
        and unit.y >= box.y - 1.0
        and unit.x1 <= box.x1 + 1.0
        and unit.y1 <= box.y1 + 1.0
    ):
        return PairEvidence("inside", 0.0, 1.0, 1.0, 0.0, confidence=observation.confidence)

    if unit.x >= box.x1 - 2.0 and same_row:
        gap = unit.x - box.x1
        if gap <= max(12.0, 0.45 * fh + 6.0):
            return PairEvidence(
                "right", max(0.0, gap), ox_ratio, oy_ratio,
                abs(unit.cy - box.cy) / max(4.0, 0.75 * uh),
                confidence=observation.confidence,
            )
    if unit.x1 <= box.x + 2.0 and same_row:
        gap = box.x - unit.x1
        if gap <= max(24.0, 0.65 * fh + 8.0):
            return PairEvidence(
                "left", max(0.0, gap), ox_ratio, oy_ratio,
                abs(unit.cy - box.cy) / max(4.0, 0.75 * uh),
                confidence=observation.confidence,
            )
    above_ok = unit.y1 <= box.y + max(4.0, 0.6 * uh) and unit.cy < box.cy
    if above_ok:
        gap = max(0.0, box.y - unit.y1)
        near_limit = max(28.0, 1.6 * max(fh, uh))
        band_contained = unit.x >= box.x - 10.0 and unit.x1 <= box.x1 + 8.0
        if gap <= near_limit and ox_ratio >= 0.18:
            return PairEvidence(
                "above", gap, ox_ratio, oy_ratio,
                _above_alignment(unit, box),
                confidence=observation.confidence,
            )
        if gap <= 320.0 and band_contained and ox_ratio >= 0.35:
            return PairEvidence(
                "group-header", gap, ox_ratio, oy_ratio,
                _above_alignment(unit, box),
                far=True, confidence=observation.confidence,
            )
    if unit.y >= box.y1 - 2.0 and unit.cy > box.cy:
        gap = unit.y - box.y1
        if gap <= max(10.0, 0.45 * fh) and ox_ratio >= 0.30:
            return PairEvidence(
                "below", max(0.0, gap), ox_ratio, oy_ratio,
                _above_alignment(unit, box),
                confidence=observation.confidence,
            )

    return None


def _structure_evidence(
    observation: TextObservation,
    field: GtField,
    structure: PageStructure,
) -> PairEvidence | None:
    """Column-header relation for ruled tables (unit in a cell above the field)."""
    unit_cell = structure.cell_for(observation.box)
    field_cell = structure.cell_for(field.box)
    if unit_cell is None or field_cell is None:
        return None
    if not structure.same_column(unit_cell, field_cell):
        return None
    if unit_cell.y1 > field_cell.y + 2.0:
        return None
    gap = field_cell.y - unit_cell.y1
    if gap > 320.0:
        return None
    return PairEvidence(
        "group-header",
        gap,
        1.0,
        0.0,
        0.0,
        far=True,
        rule_between=True,
        column_header=True,
        confidence=observation.confidence,
    )


def annotate_structure(
    evidence: PairEvidence,
    observation: TextObservation,
    field: GtField,
    structure: PageStructure | None,
) -> PairEvidence:
    if structure is None or evidence.relation not in ("above", "group-header"):
        return evidence
    evidence.rule_between = structure.rule_between_boxes(observation.box, field.box)
    unit_cell = structure.cell_for(observation.box)
    field_cell = structure.cell_for(field.box)
    if unit_cell is not None and field_cell is not None:
        evidence.same_cell = field_cell.contains(observation.box)
        evidence.column_header = (
            structure.same_column(unit_cell, field_cell)
            and unit_cell.y1 <= field_cell.y + 2.0
        )
        evidence.other_column = (
            not evidence.column_header and unit_cell.y1 <= field_cell.y + 2.0
        )
    return evidence


def pair_cost(
    observation: TextObservation,
    field: GtField,
    evidence: PairEvidence,
    weights: CostWeights,
    *,
    has_row_option: bool = False,
) -> tuple[float, dict[str, float]]:
    """Cost and its named terms for one admissible pair."""
    field_type = field.field_type if field.field_type in ("text", "multiline") else "checkbox"
    relation = evidence.relation
    uh = max(1.0, observation.box.height)
    terms: dict[str, float] = {}

    base = _RELATION_BASE.get((relation, field_type))
    if base is None:
        base = _RELATION_BASE.get((relation, "text"), 0.5)
    terms["base"] = base

    scale = _GAP_SCALE[relation](uh)
    gap_term = min(1.6, max(0.0, evidence.gap) / scale)
    if evidence.column_header:
        # A ruled column header labels every cell below it; the physical
        # distance grows with the row index but is not evidence against it.
        gap_term *= 0.35
    terms["gap"] = weights.gap * gap_term
    terms["alignment"] = weights.alignment * min(1.5, max(0.0, evidence.alignment))
    if relation in ("right", "left"):
        overlap_term = 1.0 - min(1.0, evidence.vertical_overlap)
    else:
        overlap_term = 1.0 - min(1.0, evidence.horizontal_overlap)
    terms["overlap"] = weights.overlap * max(0.0, overlap_term)

    shape = 0.0
    if is_value_like(observation.text):
        shape += 1.0
    if len(observation.text) > 110:
        shape += 0.25
    if observation.text.rstrip().endswith(":"):
        shape -= 0.10
    if relation in ("above", "group-header") and is_heading_like(observation.text):
        shape -= 0.07
    terms["shape"] = weights.shape * shape

    structure = 0.0
    if evidence.column_header:
        structure -= 0.50
    if evidence.other_column:
        structure += 1.0
    if evidence.same_cell:
        structure -= 0.25
    if relation in ("above", "group-header") and evidence.rule_between and not evidence.column_header:
        structure += 1.0
    if relation in ("right", "left") and evidence.rule_between:
        structure -= 0.25
    if relation == "group-header" and evidence.far and not evidence.column_header:
        structure += 0.15
    terms["structure"] = weights.structure * structure

    terms["confidence"] = weights.confidence * max(0.0, 1.0 - evidence.confidence)
    if evidence.confidence < 0.55:
        terms["confidence"] += 0.08

    uncertainty = 0.0
    if field.box.height < 4.0 or field.box.width < 4.0:
        uncertainty += 0.6
    if uh < 3.0 or uh > 22.0:
        uncertainty += 0.4
    if evidence.same_cell or evidence.relation == "inside":
        uncertainty += 0.2
    terms["uncertainty"] = weights.uncertainty * uncertainty

    if field_type == "checkbox":
        if relation in ("above", "group-header") and has_row_option:
            terms["type"] = weights.checkbox_with_option_above_penalty
        elif relation in ("above", "group-header"):
            terms["type"] = 0.02
        elif relation == "inside":
            terms["type"] = 0.12
        else:
            terms["type"] = 0.0
        if word_count(observation.text) > 9:
            terms["type"] += 0.06
    else:
        if relation == "right":
            terms["type"] = 0.10
        elif relation == "inside":
            terms["type"] = 0.05
        else:
            terms["type"] = 0.0
        if evidence.far and evidence.gap > 200.0:
            terms["type"] += 0.05

    total = sum(terms.values())
    return max(0.0, min(1.4, total)), {key: round(value, 6) for key, value in terms.items()}


def page_pair_costs(
    observations: Iterable[TextObservation],
    fields: Iterable[GtField],
    structure: PageStructure | None,
    weights: CostWeights,
) -> tuple[dict[tuple[str, str], PairCost], dict[str, int]]:
    """All admissible pair costs on one page, with the checkbox two-pass rule.

    Pass one measures whether a checkbox has a credible same-row option (a
    labelled option control); such a control must not fall back to a group
    header above it. Pass two applies the resulting header penalty.
    """
    fields = list(fields)
    observations = [item for item in observations if has_letters(item.text)]
    raw: dict[tuple[str, str], tuple[PairEvidence, dict[str, float], float]] = {}
    row_option: dict[str, bool] = {}
    stats = {"observations": len(observations), "admissible": 0, "fields": len(fields)}

    for field in fields:
        for observation in observations:
            evidence = relation_evidence(observation, field, structure)
            if evidence is None:
                continue
            evidence.value_like = is_value_like(observation.text)
            evidence.heading_like = is_heading_like(observation.text)
            cost, terms = pair_cost(observation, field, evidence, weights)
            raw[(field.id, observation.id)] = (evidence, terms, cost)
            stats["admissible"] += 1

    for field in fields:
        if field.field_type != "checkbox":
            continue
        row_option[field.id] = any(
            evidence.relation in ("right", "left") and cost <= 0.45
            for (field_id, _), (evidence, _terms, cost) in raw.items()
            if field_id == field.id
        )

    result: dict[tuple[str, str], PairCost] = {}
    observations_by_id = {item.id: item for item in observations}
    fields_by_id = {item.id: item for item in fields}
    for key, (evidence, terms, cost) in raw.items():
        field_id, observation_id = key
        field = fields_by_id[field_id]
        observation = observations_by_id[observation_id]
        if (
            field.field_type == "checkbox"
            and row_option.get(field_id, False)
            and evidence.relation in ("above", "group-header")
        ):
            cost, terms = pair_cost(
                observation, field, evidence, weights, has_row_option=True
            )
        result[key] = PairCost(
            field_id=field_id,
            observation_id=observation_id,
            cost=cost,
            evidence=evidence,
            terms=terms,
        )
    return result, stats
