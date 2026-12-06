"""Targeted multiline-label repair (research lab, not production).

The product already detects the multiline field boxes. This module only
re-evaluates the printed caption for those boxes when the current label is not
supported by a caption near the box. It uses the document text layer only:
no ground truth, no reference labels and no product-specific ids, coordinates
or vocabulary.

Failure modes corrected here:

* a side-row option word or left-row heading was taken as the label;
* a row heading below the field was taken instead of the column header above;
* a section heading above a tall box was taken instead of an inline caption;
* a long garbled header fragment was taken instead of the local unit
  annotation of a numeric table column.

The module is intentionally conservative: a label that is already supported by
an inline or above caption is never changed, list items and value-like text are
never promoted to labels, and a field without a credible candidate keeps its
current label.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any, Iterable, Mapping, Sequence

from ..assignment.blocks import TextBlock
from ..assignment.text import (
    canonical_text,
    has_letters,
    is_heading_like,
    is_value_like,
    word_count,
)
from ..schema import Box

_BULLET_START = re.compile(r"^\s*[-\u2013\u2014\u2022]")
_MEASUREMENT_UNIT = re.compile(
    r"^-?\s*(?:in\s+)?(?:euro|eur|cent|m2|m²|qm|quadratmeter)\s*-?$",
    re.IGNORECASE,
)


@dataclass(frozen=True)
class RepairField:
    """Minimal field view needed by the repair pass."""

    id: str
    page_index: int
    box: Box
    field_type: str
    label: str | None


@dataclass(frozen=True)
class RepairConfig:
    """Documented, form-independent tolerances of the repair pass."""

    local_gap_pt: float = 6.0
    header_gap_pt: float = 140.0
    support_similarity: float = 0.75
    max_caption_words: int = 6
    max_header_words: int = 5
    min_inline_height_ratio: float = 2.0
    max_group_heading_width_ratio: float = 0.4


@dataclass(frozen=True)
class MultilineRepair:
    """One accepted label change with its geometric evidence."""

    field_id: str
    old_label: str
    new_label: str
    reason: str
    relation: str
    gap_pt: float | None
    block_id: str
    support_kind: str
    label_relation: str | None

    def as_dict(self) -> dict[str, Any]:
        return {
            "fieldId": self.field_id,
            "oldLabel": self.old_label,
            "newLabel": self.new_label,
            "reason": self.reason,
            "relation": self.relation,
            "gapPt": None if self.gap_pt is None else round(self.gap_pt, 3),
            "blockId": self.block_id,
            "supportKind": self.support_kind,
            "labelRelation": self.label_relation,
        }


def _overlap(first: Box, second: Box, axis: str) -> float:
    if axis == "x":
        return max(0.0, min(first.x1, second.x1) - max(first.x, second.x))
    return max(0.0, min(first.y1, second.y1) - max(first.y, second.y))


def _contains(outer: Box, inner: Box, tolerance: float = 2.0) -> bool:
    return (
        inner.x >= outer.x - tolerance
        and inner.y >= outer.y - tolerance
        and inner.x1 <= outer.x1 + tolerance
        and inner.y1 <= outer.y1 + tolerance
    )


def _relation(field: Box, block: TextBlock) -> str:
    box = block.box
    overlap_x = _overlap(field, box, "x")
    overlap_y = _overlap(field, box, "y")
    if _contains(field, box):
        return "inline"
    if box.y1 <= field.y + 4 and overlap_x > 0:
        return "above"
    if box.y >= field.y1 - 4 and overlap_x > 0:
        return "below"
    if box.x1 <= field.x + 4 and overlap_y > 0:
        return "left"
    if box.x >= field.x1 - 4 and overlap_y > 0:
        return "right"
    return "other"


def _gap(field: Box, block: TextBlock) -> float:
    box = block.box
    relation = _relation(field, block)
    if relation == "above":
        return field.y - box.y1
    if relation == "below":
        return box.y - field.y1
    if relation == "left":
        return field.x - box.x1
    if relation == "right":
        return box.x - field.x1
    return 0.0


def _token_similarity(left: str, right: str) -> float:
    first = set(canonical_text(left).split())
    second = set(canonical_text(right).split())
    if not first or not second:
        return 0.0
    return len(first & second) / len(first)


def _is_unit_annotation(text: str) -> bool:
    """A measurement-unit annotation is a valid numeric-column caption."""
    folded = canonical_text(text)
    return bool(_MEASUREMENT_UNIT.match(folded))


def _is_list_block(block: TextBlock) -> bool:
    first_line = block.text.strip().split("\n")[0]
    return bool(_BULLET_START.match(first_line)) and not _is_unit_annotation(block.text)


def _is_prose(text: str) -> bool:
    words = word_count(text)
    return words > 10 or ("?" in text and words > 5) or (text.strip().endswith(".") and words > 6)


def _is_group_heading(block: TextBlock, page_width: float) -> bool:
    return page_width > 0 and block.box.width > 0.4 * page_width


def _is_short_caption(block: TextBlock, page_width: float, config: RepairConfig) -> bool:
    text = block.text
    return (
        has_letters(text)
        and word_count(text) <= config.max_caption_words
        and not is_value_like(text)
        and not _is_list_block(block)
        and not _is_prose(text)
        and not _is_group_heading(block, page_width)
    )


def _is_header_candidate(block: TextBlock, page_width: float, config: RepairConfig) -> bool:
    text = block.text
    if _is_list_block(block) or is_value_like(text) or _is_prose(text):
        return False
    if _is_group_heading(block, page_width):
        return False
    if _is_unit_annotation(text):
        return True
    return is_heading_like(text) and word_count(text) <= config.max_header_words


def _support(
    field: Box,
    label: str,
    blocks: Sequence[TextBlock],
    page_width: float,
    config: RepairConfig,
) -> tuple[bool, str, float, str | None, TextBlock | None]:
    """Return whether the current label is a supported caption near the field."""
    best = 0.0
    relation: str | None = None
    block: TextBlock | None = None
    for candidate in blocks:
        candidate_relation = _relation(field, candidate)
        if candidate_relation == "inline" or (
            candidate_relation == "above" and _gap(field, candidate) <= config.header_gap_pt
        ):
            similarity = (
                1.0
                if canonical_text(label) == canonical_text(candidate.text)
                else _token_similarity(label, candidate.text)
            )
            if similarity > best:
                best = similarity
                relation = candidate_relation
                block = candidate
    if block is not None and canonical_text(label) == canonical_text(block.text):
        return True, "exact", best, relation, block
    if (
        block is not None
        and best >= config.support_similarity
        and (is_heading_like(block.text) or _is_unit_annotation(block.text))
    ):
        return True, "heading", best, relation, block
    return False, "none", best, relation, block


def _label_relation(
    field: Box, label: str, blocks: Sequence[TextBlock]
) -> tuple[str | None, float, TextBlock | None]:
    """Where the current label text actually sits relative to the field."""
    best = 0.0
    relation: str | None = None
    block: TextBlock | None = None
    for candidate in blocks:
        similarity = (
            1.0
            if canonical_text(label) == canonical_text(candidate.text)
            else _token_similarity(label, candidate.text)
        )
        if similarity > best:
            best = similarity
            relation = _relation(field, candidate)
            block = candidate
    if best < 0.5:
        return None, best, None
    return relation, best, block


def _repair_for_field(
    field: RepairField,
    blocks: Sequence[TextBlock],
    page_width: float,
    config: RepairConfig,
) -> MultilineRepair | None:
    label = field.label
    if not label:
        return None
    supported, support_kind, similarity, support_relation, support_block = _support(
        field.box, label, blocks, page_width, config
    )
    label_relation, _label_score, _label_block = _label_relation(field.box, label, blocks)

    inline = [
        (block.box.y, block)
        for block in blocks
        if _relation(field.box, block) == "inline"
        and _is_short_caption(block, page_width, config)
    ]
    if inline:
        inline.sort(key=lambda item: item[0])
        inline_block = inline[0][1]
        tall_enough = field.box.height >= config.min_inline_height_ratio * inline_block.box.height
        if (not supported) or (
            support_relation == "above"
            and support_block is not None
            and _gap(field.box, support_block) > config.local_gap_pt
            and tall_enough
        ):
            return MultilineRepair(
                field_id=field.id,
                old_label=label,
                new_label=inline_block.text,
                reason="inline_caption",
                relation="inline",
                gap_pt=None,
                block_id=inline_block.id,
                support_kind=support_kind,
                label_relation=label_relation,
            )

    if supported:
        return None

    candidates: list[tuple[float, TextBlock, str]] = []
    for block in blocks:
        relation = _relation(field.box, block)
        gap = _gap(field.box, block)
        if relation == "above" and gap <= config.local_gap_pt:
            if _is_short_caption(block, page_width, config):
                candidates.append((gap, block, "local_above_caption"))
        elif relation == "above" and gap <= config.header_gap_pt:
            if _is_unit_annotation(block.text) and not _is_list_block(block) and not is_value_like(block.text):
                candidates.append((gap, block, "unit_annotation"))
            elif (
                is_heading_like(block.text)
                and label_relation == "below"
                and not _is_list_block(block)
                and not is_value_like(block.text)
                and not _is_prose(block.text)
                and word_count(block.text) <= config.max_header_words
            ):
                candidates.append((gap, block, "column_header"))
    if not candidates:
        return None
    candidates.sort(key=lambda item: item[0])
    gap, block, reason = candidates[0]
    return MultilineRepair(
        field_id=field.id,
        old_label=label,
        new_label=block.text,
        reason=reason,
        relation="above",
        gap_pt=gap,
        block_id=block.id,
        support_kind=support_kind,
        label_relation=label_relation,
    )


def repair_multiline_labels(
    fields: Iterable[RepairField],
    blocks_by_page: Mapping[int, Sequence[TextBlock]],
    page_widths: Mapping[int, float],
    config: RepairConfig | None = None,
) -> list[MultilineRepair]:
    """Return deterministic multiline label repairs, sorted by field id."""
    config = config or RepairConfig()
    repairs: list[MultilineRepair] = []
    for field in fields:
        if field.field_type != "multiline":
            continue
        blocks = blocks_by_page.get(field.page_index, ())
        width = page_widths.get(field.page_index, 0.0)
        repair = _repair_for_field(field, blocks, width, config)
        if repair is not None:
            repairs.append(repair)
    repairs.sort(key=lambda item: item.field_id)
    return repairs


def apply_repairs(run: dict[str, Any], repairs: Iterable[MultilineRepair]) -> dict[str, Any]:
    """Return a copy of a production run with repaired labels applied."""
    by_id = {repair.field_id: repair.new_label for repair in repairs}
    repaired = {
        **run,
        "content": {
            **run.get("content", {}),
            "suggestions": [
                {**suggestion, "labelText": by_id.get(suggestion["id"], suggestion.get("labelText"))}
                for suggestion in run.get("content", {}).get("suggestions", [])
            ],
        },
    }
    return repaired
