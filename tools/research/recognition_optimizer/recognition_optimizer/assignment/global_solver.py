"""Global label assignment as a capacitated assignment problem.

The page is solved as one optimisation problem, never greedily per field:

* printed captions are first grouped into deterministic text blocks
  (:mod:`blocks`), so a wrapped multi-line caption is one label unit;
* rows = fields, columns = assignment slots plus one dummy column per field;
* dummy rows represent unused slots; the square augmenting matrix therefore
  contains explicit dummy nodes for both "field stays unresolved" and "text
  block unused";
* ``scipy.optimize.linear_sum_assignment`` solves it exactly in O(n^3);
* a text block may own several slots when it is a credible group/column
  header, which is the only place a 1:many assignment is permitted.

The solver never forces a field onto a text block: the dummy column costs the
documented unresolved penalty, so a weak pair stays unresolved.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

import numpy as np
from scipy.optimize import linear_sum_assignment

from ..schema import Box, GtField
from .blocks import BlockConfig, TextBlock, build_blocks
from .cost import ColumnHeaderConfig, CostWeights, column_header_fields, page_pair_costs
from .model import (
    Assignment,
    AssignmentResult,
    PageAssignment,
    PairCost,
    TextObservation,
)
from .structure import PageStructure
from .text import canonical_text

_BIG = 1.0e6
_TIE_BREAK = 1.0e-9


@dataclass(frozen=True)
class SolverConfig:
    max_header_capacity: int = 32
    max_column_header_gap_pt: float = 420.0
    max_column_header_nearest_gap_pt: float = 64.0
    max_column_row_pitch_pt: float = 72.0
    min_column_header_fields: int = 2
    min_band_overlap: float = 0.60
    max_header_width_ratio: float = 1.35
    boundary_width_ratio: float = 0.60

    def column_config(self) -> ColumnHeaderConfig:
        return ColumnHeaderConfig(
            max_gap_pt=self.max_column_header_gap_pt,
            max_nearest_gap_pt=self.max_column_header_nearest_gap_pt,
            max_row_pitch_pt=self.max_column_row_pitch_pt,
            min_fields=self.min_column_header_fields,
            min_band_overlap=self.min_band_overlap,
            max_header_width_ratio=self.max_header_width_ratio,
            boundary_width_ratio=self.boundary_width_ratio,
        )

    def as_dict(self) -> dict[str, float | int]:
        return {
            "maxHeaderCapacity": self.max_header_capacity,
            "maxColumnHeaderGapPt": self.max_column_header_gap_pt,
            "maxColumnHeaderNearestGapPt": self.max_column_header_nearest_gap_pt,
            "maxColumnRowPitchPt": self.max_column_row_pitch_pt,
            "minColumnHeaderFields": self.min_column_header_fields,
            "minBandOverlap": self.min_band_overlap,
            "maxHeaderWidthRatio": self.max_header_width_ratio,
            "boundaryWidthRatio": self.boundary_width_ratio,
        }


def _sort_observations(observations: Iterable[TextObservation]) -> list[TextObservation]:
    return sorted(
        observations,
        key=lambda item: (item.page_index, round(item.box.y, 3), round(item.box.x, 3), item.text, item.id),
    )


def _sort_fields(fields: Iterable[GtField]) -> list[GtField]:
    return sorted(fields, key=lambda item: (item.page_index, item.id))


def _row_group_header_fields(
    block: TextBlock,
    pairs: list[PairCost],
    fields_by_id: dict[str, GtField],
    weights: CostWeights,
) -> list[str]:
    """Fields on one row that a single heading labels side by side.

    Stacked fields are never shared through this rule; a column header has to
    pass :func:`column_header_fields`, so an ordinary label cannot leak to the
    next field further down the page.
    """
    strong = [
        pair
        for pair in pairs
        if pair.cost <= weights.header_capacity_cost
        and pair.evidence.relation in ("above", "group-header")
        and pair.evidence.heading_like
        and pair.evidence.horizontal_overlap >= 0.60
    ]
    if len(strong) < 2:
        return []
    members = [fields_by_id[pair.field_id] for pair in strong if pair.field_id in fields_by_id]
    if len(members) < 2:
        return []
    heights = [max(1.0, member.box.height) for member in members]
    centres = [member.box.cy for member in members]
    if max(centres) - min(centres) > max(12.0, 0.75 * max(heights)):
        return []
    return [pair.field_id for pair in strong]


def _capacities(
    blocks: list[TextBlock],
    fields: list[GtField],
    costs: dict[tuple[str, str], PairCost],
    weights: CostWeights,
    config: SolverConfig,
    columns: dict[str, list[str]],
) -> dict[str, int]:
    fields_by_id = {field.id: field for field in fields}
    pairs_by_block: dict[str, list[PairCost]] = {item.id: [] for item in blocks}
    for (_field_id, block_id), pair in costs.items():
        pairs_by_block[block_id].append(pair)
    capacities: dict[str, int] = {}
    for block in blocks:
        domain = set(columns.get(block.id, []))
        domain.update(
            _row_group_header_fields(block, pairs_by_block[block.id], fields_by_id, weights)
        )
        if len(domain) >= 2:
            capacities[block.id] = min(config.max_header_capacity, len(domain))
        else:
            capacities[block.id] = 1
    return capacities


def _augmented_matrix(
    fields: list[GtField],
    blocks: list[TextBlock],
    capacities: dict[str, int],
    costs: dict[tuple[str, str], PairCost],
    unresolved_penalty: float,
) -> tuple[np.ndarray, list[tuple[str, int]]]:
    slots: list[tuple[str, int]] = []
    for block in blocks:
        for index in range(capacities.get(block.id, 1)):
            slots.append((block.id, index))
    n_fields = len(fields)
    n_slots = len(slots)
    size = n_fields + n_slots
    matrix = np.full((size, size), _BIG, dtype=float)

    for row, field in enumerate(fields):
        for column, (block_id, _index) in enumerate(slots):
            pair = costs.get((field.id, block_id))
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
    blocks: list[TextBlock],
    costs: dict[tuple[str, str], PairCost],
    weights: CostWeights,
    config: SolverConfig,
    columns: dict[str, list[str]],
) -> tuple[dict[str, tuple[TextBlock, PairCost | None]], dict[str, dict]]:
    capacities = _capacities(blocks, fields, costs, weights, config, columns)
    matrix, slots = _augmented_matrix(
        fields, blocks, capacities, costs, weights.unresolved_penalty
    )
    row_ind, col_ind = linear_sum_assignment(matrix)
    chosen: dict[str, tuple[TextBlock, PairCost | None]] = {}
    detail: dict[str, dict] = {}
    block_by_id = {item.id: item for item in blocks}
    for row, column in zip(row_ind, col_ind):
        if row >= len(fields):
            continue
        field = fields[row]
        if column >= len(slots):
            chosen[field.id] = (None, None)
            continue
        block_id, slot_index = slots[column]
        block = block_by_id[block_id]
        chosen[field.id] = (block, costs.get((field.id, block_id)))
        detail[field.id] = {"slotIndex": slot_index, "capacity": capacities.get(block_id, 1)}
    return chosen, detail


def _available_best(
    field: GtField,
    costs: dict[tuple[str, str], PairCost],
    assigned: dict[str, str],
    blocks_by_id: dict[str, TextBlock],
    exclude_block_id: str | None,
    unresolved_penalty: float,
) -> tuple[float, dict | None]:
    best_cost = unresolved_penalty
    best: dict | None = None
    for (field_id, block_id), pair in costs.items():
        if field_id != field.id:
            continue
        if block_id == exclude_block_id:
            continue
        owner = assigned.get(block_id)
        if owner is not None and owner != field.id:
            continue
        if pair.cost < best_cost:
            best_cost = pair.cost
            block = blocks_by_id.get(block_id)
            best = {
                "blockId": block_id,
                "observationId": block.anchor.id if block is not None else None,
                "text": block.text if block is not None else None,
                "cost": round(pair.cost, 4),
                "relation": pair.evidence.relation,
                "gapPt": round(pair.evidence.gap, 3),
            }
    return best_cost, best


def _box_gap(line: Box, field: Box) -> float:
    dx = max(0.0, max(line.x - field.x1, field.x - line.x1))
    dy = max(0.0, max(line.y - field.y1, field.y - line.y1))
    return (dx * dx + dy * dy) ** 0.5


def _anchor(block: TextBlock, field: GtField) -> TextObservation:
    return min(block.lines, key=lambda line: (round(_box_gap(line.box, field.box), 3), line.id))


def solve_document(
    document_id: str,
    text_source: str,
    fields: Iterable[GtField],
    observations: Iterable[TextObservation],
    structures: dict[int, PageStructure] | None = None,
    *,
    weights: CostWeights | None = None,
    config: SolverConfig | None = None,
    block_config: BlockConfig | None = None,
) -> AssignmentResult:
    """Assign every page of a document in one global optimisation per page."""
    weights = weights or CostWeights()
    config = config or SolverConfig()
    structures = structures or {}
    fields_sorted = _sort_fields(fields)
    observations_sorted = _sort_observations(observations)
    blocks_sorted = build_blocks(observations_sorted, block_config)
    fields_by_page: dict[int, list[GtField]] = {}
    for field in fields_sorted:
        fields_by_page.setdefault(field.page_index, []).append(field)
    blocks_by_page: dict[int, list[TextBlock]] = {}
    for block in blocks_sorted:
        blocks_by_page.setdefault(block.page_index, []).append(block)

    pages: list[PageAssignment] = []
    for page_index in sorted(set(fields_by_page) | set(blocks_by_page)):
        page_fields = fields_by_page.get(page_index, [])
        page_blocks = blocks_by_page.get(page_index, [])
        structure = structures.get(page_index)
        columns = column_header_fields(
            page_blocks, page_fields, config.column_config()
        )
        costs, stats = page_pair_costs(
            page_blocks, page_fields, structure, weights, column_headers=columns
        )
        chosen, detail = _solve_page(
            page_fields, page_blocks, costs, weights, config, columns
        )
        assigned_owner: dict[str, str] = {}
        for field in page_fields:
            block, _pair = chosen.get(field.id, (None, None))
            if block is not None:
                assigned_owner[block.id] = field.id

        block_map = {block.id: block for block in page_blocks}
        assignments: list[Assignment] = []
        for field in page_fields:
            block, pair = chosen.get(field.id, (None, None))
            field_type = field.field_type if field.field_type in ("text", "multiline") else "checkbox"
            if block is None:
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
                    field, costs, assigned_owner, block_map, None, weights.unresolved_penalty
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
                block_map,
                block.id,
                weights.unresolved_penalty,
            )
            margin = margin_cost - pair.cost if pair is not None else None
            if pair is not None and pair.cost <= weights.ambiguous_cost and (margin or 0.0) >= weights.ambiguity_margin:
                status = "assigned"
            else:
                status = "ambiguous"
            anchor = _anchor(block, field)
            side_relation = (
                pair is not None
                and pair.evidence.relation in ("right", "left", "below", "inside")
            )
            label_text = anchor.text if side_relation else block.text
            assignments.append(
                Assignment(
                    field_id=field.id,
                    page_index=field.page_index,
                    field_type=field_type,
                    box=field.box,
                    status=status,
                    label=label_text,
                    canonical_label=canonical_text(label_text),
                    spans=[
                        {
                            "observationId": line.id,
                            "text": line.text,
                            "rect": {
                                "x": round(line.box.x, 3),
                                "y": round(line.box.y, 3),
                                "width": round(line.box.width, 3),
                                "height": round(line.box.height, 3),
                            },
                        }
                        for line in block.lines
                    ],
                    observation_id=anchor.id,
                    cost=pair.cost if pair is not None else None,
                    margin=margin,
                    runner_up=runner_up,
                    evidence={
                        "decision": "globally optimal assignment",
                        "blockId": block.id,
                        "lineCount": len(block.lines),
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
        "blocks": {
            "maxGapRatio": (block_config or BlockConfig()).max_gap_ratio,
            "minOverlapRatio": (block_config or BlockConfig()).min_overlap_ratio,
            "maxHeightRatio": (block_config or BlockConfig()).max_height_ratio,
        },
        "solverName": "scipy.optimize.linear_sum_assignment with dummy nodes",
    }
    return AssignmentResult(document_id, text_source, pages, config_dict)
