"""Global label assignment as a capacitated assignment problem.

The page is solved as one optimisation problem, never greedily per field:

* rows = fields, columns = assignment slots plus one dummy column per field;
* dummy rows represent unused slots; the square augmenting matrix therefore
  contains explicit dummy nodes for both "field stays unresolved" and "text
  line unused";
* ``scipy.optimize.linear_sum_assignment`` solves it exactly in O(n^3);
* a text line may own several slots when it is a credible group/column header,
  which is the only place a 1:many assignment is permitted.

The solver never forces a field onto a line: the dummy column costs the
documented unresolved penalty, so a weak pair stays unresolved.
"""
from __future__ import annotations

from dataclasses import dataclass, replace
from typing import Iterable

import numpy as np
from scipy.optimize import linear_sum_assignment

from ..schema import GtField
from .cost import CostWeights, page_pair_costs
from .model import (
    Assignment,
    AssignmentResult,
    PageAssignment,
    PairCost,
    TextObservation,
)
from .structure import PageStructure
from .text import canonical_text, display_text, has_letters, is_value_like

_BIG = 1.0e6
_TIE_BREAK = 1.0e-9


@dataclass(frozen=True)
class SolverConfig:
    max_header_capacity: int = 32
    max_caption_extra_lines: int = 2
    caption_gap_ratio: float = 1.2
    caption_overlap_ratio: float = 0.60
    caption_height_ratio: float = 1.6

    def as_dict(self) -> dict[str, float | int]:
        return {
            "maxHeaderCapacity": self.max_header_capacity,
            "maxCaptionExtraLines": self.max_caption_extra_lines,
            "captionGapRatio": self.caption_gap_ratio,
            "captionOverlapRatio": self.caption_overlap_ratio,
            "captionHeightRatio": self.caption_height_ratio,
        }


def _sort_observations(observations: Iterable[TextObservation]) -> list[TextObservation]:
    return sorted(
        observations,
        key=lambda item: (item.page_index, round(item.box.y, 3), round(item.box.x, 3), item.text, item.id),
    )


def _sort_fields(fields: Iterable[GtField]) -> list[GtField]:
    return sorted(fields, key=lambda item: (item.page_index, item.id))


def _header_domain(
    observation: TextObservation,
    pairs: list[PairCost],
    weights: CostWeights,
) -> list[str]:
    """Fields for which this line is a credible shared header."""
    if not observation.text.strip():
        return []
    strong = [pair for pair in pairs if pair.cost <= weights.header_capacity_cost]
    if not strong:
        return []
    domain = []
    for pair in strong:
        evidence = pair.evidence
        if evidence.column_header:
            domain.append(pair.field_id)
        elif (
            evidence.relation in ("above", "group-header")
            and evidence.heading_like
            and evidence.horizontal_overlap >= 0.60
        ):
            domain.append(pair.field_id)
    return domain


def _capacities(
    observations: list[TextObservation],
    fields: list[GtField],
    costs: dict[tuple[str, str], PairCost],
    weights: CostWeights,
    config: SolverConfig,
) -> dict[str, int]:
    pairs_by_observation: dict[str, list[PairCost]] = {item.id: [] for item in observations}
    for (field_id, observation_id), pair in costs.items():
        pairs_by_observation[observation_id].append(pair)
    capacities: dict[str, int] = {}
    for observation in observations:
        domain = _header_domain(observation, pairs_by_observation[observation.id], weights)
        if len(domain) >= 2:
            capacities[observation.id] = min(config.max_header_capacity, len(domain))
        else:
            capacities[observation.id] = 1
    return capacities


def _augmented_matrix(
    fields: list[GtField],
    observations: list[TextObservation],
    capacities: dict[str, int],
    costs: dict[tuple[str, str], PairCost],
    unresolved_penalty: float,
) -> tuple[np.ndarray, list[tuple[str, int]]]:
    slots: list[tuple[str, int]] = []
    for observation in observations:
        for index in range(capacities.get(observation.id, 1)):
            slots.append((observation.id, index))
    n_fields = len(fields)
    n_slots = len(slots)
    size = n_fields + n_slots
    matrix = np.full((size, size), _BIG, dtype=float)

    for row, field in enumerate(fields):
        for column, (observation_id, _index) in enumerate(slots):
            pair = costs.get((field.id, observation_id))
            if pair is not None:
                matrix[row, column] = pair.cost
        matrix[row, n_slots + row] = unresolved_penalty
    for index in range(n_slots):
        row = n_fields + index
        matrix[row, :n_slots] = 0.0
        matrix[row, n_slots:] = 0.0

    rank = np.arange(size, dtype=float)[:, None] * size + np.arange(size, dtype=float)[None, :]
    matrix = matrix + _TIE_BREAK * rank
    return matrix, slots


def _solve_page(
    fields: list[GtField],
    observations: list[TextObservation],
    costs: dict[tuple[str, str], PairCost],
    weights: CostWeights,
    config: SolverConfig,
) -> tuple[dict[str, tuple[TextObservation, PairCost | None]], dict[str, dict]]:
    capacities = _capacities(observations, fields, costs, weights, config)
    matrix, slots = _augmented_matrix(
        fields, observations, capacities, costs, weights.unresolved_penalty
    )
    row_ind, col_ind = linear_sum_assignment(matrix)
    chosen: dict[str, tuple[TextObservation, PairCost | None]] = {}
    detail: dict[str, dict] = {}
    observation_by_id = {item.id: item for item in observations}
    for row, column in zip(row_ind, col_ind):
        if row >= len(fields):
            continue
        field = fields[row]
        if column >= len(slots):
            chosen[field.id] = (None, None)
            continue
        observation_id, slot_index = slots[column]
        observation = observation_by_id[observation_id]
        chosen[field.id] = (observation, costs.get((field.id, observation_id)))
        detail[field.id] = {"slotIndex": slot_index, "capacity": capacities.get(observation_id, 1)}
    return chosen, detail


def _available_best(
    field: GtField,
    costs: dict[tuple[str, str], PairCost],
    assigned: dict[str, str],
    observations_by_id: dict[str, TextObservation],
    exclude_observation_id: str | None,
    unresolved_penalty: float,
) -> tuple[float, dict | None]:
    best_cost = unresolved_penalty
    best: dict | None = None
    for (field_id, observation_id), pair in costs.items():
        if field_id != field.id:
            continue
        if observation_id == exclude_observation_id:
            continue
        owner = assigned.get(observation_id)
        if owner is not None and owner != field.id:
            continue
        if pair.cost < best_cost:
            best_cost = pair.cost
            observation = observations_by_id.get(observation_id)
            best = {
                "observationId": observation_id,
                "text": observation.text if observation is not None else None,
                "cost": round(pair.cost, 4),
                "relation": pair.evidence.relation,
                "gapPt": round(pair.evidence.gap, 3),
            }
    return best_cost, best


def _continues_caption(
    upper: TextObservation,
    lower: TextObservation,
    page_width: float,
) -> bool:
    """Generic evidence that ``upper`` is the first line of ``lower``'s caption.

    A completed sentence (?, ., !, :) never continues upward. Wrapped text
    continues at a hyphen, a comma, a lowercase/opening-bracket continuation,
    or as a short centred heading block.
    """
    top = upper.text.strip()
    bottom = lower.text.strip()
    if not top or not bottom:
        return False
    if top.endswith(("?", ".", "!", ":")):
        return False
    if top.endswith(("\u00ad", "-", "\u2010", "\u2011")) and bottom[:1].islower():
        return True
    if top.endswith(","):
        return True
    if bottom[:1].islower() or bottom[:1] in "(-":
        return True
    if len(top.split()) <= 4 and page_width > 0:
        upper_narrow = upper.box.width <= 0.5 * page_width
        lower_narrow = lower.box.width <= 0.5 * page_width
        centre_gap = abs(upper.box.cx - lower.box.cx)
        if upper_narrow and lower_narrow and centre_gap <= 0.2 * max(1.0, lower.box.width):
            return True
    return False


def _caption_spans(
    observation: TextObservation,
    page_observations: list[TextObservation],
    assigned_owner: dict[str, str],
    config: SolverConfig,
    page_width: float,
) -> list[TextObservation]:
    spans = [observation]
    current = observation
    used = {observation.id}
    for _ in range(config.max_caption_extra_lines):
        base_height = max(1.0, current.box.height)
        best = None
        for candidate in page_observations:
            if candidate.id in used:
                continue
            if candidate.id in assigned_owner:
                continue
            if is_value_like(candidate.text) or not has_letters(candidate.text):
                continue
            gap = current.box.y - candidate.box.y1
            if gap < -1.0 or gap > config.caption_gap_ratio * base_height:
                continue
            overlap = max(
                0.0,
                min(candidate.box.x1, current.box.x1) - max(candidate.box.x, current.box.x),
            )
            narrow = min(candidate.box.width, current.box.width)
            aligned = abs(candidate.box.x - current.box.x) <= 2.5
            if narrow > 0 and overlap < config.caption_overlap_ratio * narrow and not aligned:
                continue
            height_ratio = candidate.box.height / base_height
            if height_ratio > config.caption_height_ratio or height_ratio < 1.0 / config.caption_height_ratio:
                continue
            if not _continues_caption(candidate, current, page_width):
                continue
            if best is None or candidate.box.y1 > best.box.y1:
                best = candidate
        if best is None:
            break
        spans.insert(0, best)
        used.add(best.id)
        current = best
    return spans


def solve_document(
    document_id: str,
    text_source: str,
    fields: Iterable[GtField],
    observations: Iterable[TextObservation],
    structures: dict[int, PageStructure] | None = None,
    *,
    weights: CostWeights | None = None,
    config: SolverConfig | None = None,
) -> AssignmentResult:
    """Assign every page of a document in one global optimisation per page."""
    weights = weights or CostWeights()
    config = config or SolverConfig()
    structures = structures or {}
    fields_sorted = _sort_fields(fields)
    observations_sorted = _sort_observations(observations)
    fields_by_page: dict[int, list[GtField]] = {}
    for field in fields_sorted:
        fields_by_page.setdefault(field.page_index, []).append(field)
    observations_by_page: dict[int, list[TextObservation]] = {}
    for observation in observations_sorted:
        observations_by_page.setdefault(observation.page_index, []).append(observation)

    pages: list[PageAssignment] = []
    for page_index in sorted(set(fields_by_page) | set(observations_by_page)):
        page_fields = fields_by_page.get(page_index, [])
        page_observations = observations_by_page.get(page_index, [])
        structure = structures.get(page_index)
        costs, stats = page_pair_costs(page_observations, page_fields, structure, weights)
        chosen, detail = _solve_page(
            page_fields, page_observations, costs, weights, config
        )
        assigned_owner: dict[str, str] = {}
        for field in page_fields:
            observation, _pair = chosen.get(field.id, (None, None))
            if observation is not None:
                assigned_owner[observation.id] = field.id

        observation_map = {item.id: item for item in page_observations}
        assignments: list[Assignment] = []
        for field in page_fields:
            observation, pair = chosen.get(field.id, (None, None))
            field_type = field.field_type if field.field_type in ("text", "multiline") else "checkbox"
            if observation is None:
                field_pairs = [
                    item for key, item in costs.items() if key[0] == field.id
                ]
                if not field_pairs:
                    assignments.append(
                        Assignment(
                            field_id=field.id,
                            page_index=field.page_index,
                            field_type=field_type,
                            box=field.box,
                            status="unresolved",
                            evidence={"decision": "no admissible pair"},
                        )
                    )
                    continue
                _best_cost, runner_up = _available_best(
                    field, costs, assigned_owner, observation_map, None, weights.unresolved_penalty
                )
                actual = min(item.cost for item in field_pairs)
                near = actual <= weights.unresolved_penalty + weights.ambiguity_margin
                status = "ambiguous" if near else "unresolved"
                assignments.append(
                    Assignment(
                        field_id=field.id,
                        page_index=field.page_index,
                        field_type=field_type,
                        box=field.box,
                        status=status,
                        runner_up=runner_up,
                        margin=round(actual - weights.unresolved_penalty, 4),
                        evidence={
                            "decision": "no admissible pair above the unresolved penalty"
                            if actual > weights.unresolved_penalty
                            else "capacity consumed by competing fields",
                        },
                    )
                )
                continue
            margin_cost, runner_up = _available_best(
                field,
                costs,
                assigned_owner,
                observation_map,
                observation.id,
                weights.unresolved_penalty,
            )
            margin = margin_cost - pair.cost if pair is not None else None
            if pair is not None and pair.cost <= weights.ambiguous_cost and (margin or 0.0) >= weights.ambiguity_margin:
                status = "assigned"
            else:
                status = "ambiguous"
            page_width = max(
                (item.box.x1 for item in page_observations), default=0.0
            )
            spans = (
                _caption_spans(
                    observation,
                    page_observations,
                    assigned_owner,
                    config,
                    page_width,
                )
                if pair is not None and pair.evidence.relation in ("above", "group-header")
                else [observation]
            )
            text = display_text([span.text for span in spans])
            assignments.append(
                Assignment(
                    field_id=field.id,
                    page_index=field.page_index,
                    field_type=field_type,
                    box=field.box,
                    status=status,
                    label=text,
                    canonical_label=canonical_text(text),
                    spans=[
                        {
                            "observationId": span.id,
                            "text": span.text,
                            "rect": {
                                "x": round(span.box.x, 3),
                                "y": round(span.box.y, 3),
                                "width": round(span.box.width, 3),
                                "height": round(span.box.height, 3),
                            },
                        }
                        for span in spans
                    ],
                    cost=pair.cost if pair is not None else None,
                    margin=margin,
                    runner_up=runner_up,
                    evidence={
                        "decision": "globally optimal assignment",
                        "pair": pair.evidence.as_dict() if pair is not None else None,
                        "terms": pair.terms if pair is not None else None,
                        **detail.get(field.id, {}),
                    },
                )
            )
        by_label: dict[str, list[str]] = {}
        for assignment in assignments:
            if assignment.canonical_label:
                by_label.setdefault(assignment.canonical_label, []).append(assignment.field_id)
        for assignment in assignments:
            if assignment.canonical_label and len(by_label[assignment.canonical_label]) > 1:
                assignment.shared_with = [
                    field_id
                    for field_id in by_label[assignment.canonical_label]
                    if field_id != assignment.field_id
                ]
        assignments.sort(key=lambda item: item.field_id)
        pages.append(
            PageAssignment(
                page_index=page_index,
                assignments=assignments,
                observations=stats["observations"],
                candidates=stats["admissible"],
                shared_labels=sum(1 for item in assignments if item.shared_with) // 2,
            )
        )
    config_dict = {
        "weights": weights.as_dict(),
        "solver": config.as_dict(),
        "solverName": "scipy.optimize.linear_sum_assignment with dummy nodes",
    }
    return AssignmentResult(document_id, text_source, pages, config_dict)
