"""Deterministic grouping of stacked text lines into one caption block.

A printed caption is often split over several text-layer lines (wrapped
sentences, two-line column headers, hyphenated words). The assignment solver
treats such a block as one label unit, so a multi-line caption can neither be
split between two fields nor lose its upper lines to a competing field.

Grouping uses only geometry and text shape: vertical proximity, horizontal
continuity, line-height similarity and explicit continuation cues (hyphen,
comma, colon, list bullet, opening bracket, lowercase continuation, a short
centred heading over its continuation). It never uses form-specific
coordinates or vocabulary.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

from ..schema import Box
from .model import TextObservation
from .text import display_text, has_letters, is_value_like

_SOFT_HYPHENS = ("\u00ad", "-", "\u2010", "\u2011", "\u2012", "\u2013", "\u2014")
_STRONG_ENDINGS = (",", "/", "&", ":", ";")
_BULLET_STARTS = "-(\u2013\u2014\u2022"
_QUOTE_STARTS = "\u201e\u201c\u0027\u0022"
_WEAK_GAP_RATIO = 0.40


@dataclass(frozen=True)
class BlockConfig:
    """Documented, form-independent caption grouping tolerances."""

    max_gap_ratio: float = 0.90
    min_gap_pt: float = -2.5
    min_overlap_ratio: float = 0.55
    max_height_ratio: float = 1.55
    indent_tolerance_pt: float = 6.0
    max_heading_words: int = 4
    centre_tolerance_ratio: float = 0.20


@dataclass(frozen=True)
class TextBlock:
    """One printed caption; ``lines`` are ordered top to bottom."""

    id: str
    page_index: int
    index: int
    text: str
    box: Box
    confidence: float
    source: str
    lines: tuple[TextObservation, ...]

    @property
    def anchor(self) -> TextObservation:
        """Bottom line: the line physically closest to a field below the block."""
        return self.lines[-1]


def _overlap(first: Box, second: Box) -> float:
    return max(0.0, min(first.x1, second.x1) - max(first.x, second.x))


def _overlap_ratio(first: Box, second: Box) -> float:
    narrower = min(first.width, second.width)
    return _overlap(first, second) / narrower if narrower > 0 else 0.0


def _horizontally_continuous(upper: Box, lower: Box, config: BlockConfig) -> bool:
    if _overlap_ratio(upper, lower) >= config.min_overlap_ratio:
        return True
    return (
        abs(upper.x - lower.x) <= config.indent_tolerance_pt
        and _overlap_ratio(upper, lower) >= 0.35
        and max(upper.width, lower.width) <= 1.9 * min(upper.width, lower.width)
    )


def _short_centred_heading(upper: TextObservation, lower: TextObservation, config: BlockConfig) -> bool:
    """A short heading centred over its narrower continuation line."""
    if len(upper.text.split()) > config.max_heading_words:
        return False
    if not lower.text[:1].isupper():
        return False
    if not (upper.box.x + 1.0 <= lower.box.x and lower.box.x1 <= upper.box.x1 - 1.0):
        return False
    centre_gap = abs(upper.box.cx - lower.box.cx)
    return centre_gap <= config.centre_tolerance_ratio * max(1.0, lower.box.width)


_CONNECTORS = frozenset(
    {
        "und", "oder", "bzw.", "sowie", "der", "die", "das", "zur", "zum", "des", "den", "dem",
        "in", "im", "am", "an", "auf", "aus", "bei", "beim", "für", "von", "vom", "vor", "mit",
        "nach", "über", "unter", "zwischen", "durch", "gegen", "ohne", "um", "zu", "per",
    }
)


def _strong_continuation(upper: TextObservation, lower: TextObservation, config: BlockConfig) -> bool:
    """Unambiguous evidence that two stacked lines form one printed caption."""
    top = upper.text.rstrip()
    bottom = lower.text.lstrip()
    if not top or not bottom:
        return False
    if top.endswith(("?", ".")) and bottom[:1] == "(":
        return True
    if top.endswith(("?", ".", "!")):
        return False
    if top.endswith(_SOFT_HYPHENS):
        return True
    if top.endswith(_STRONG_ENDINGS):
        return True
    if top.rstrip("\u00ad").split()[-1:]:
        last_word = top.rstrip("\u00ad").split()[-1].casefold()
        if last_word in _CONNECTORS:
            return True
    if bottom[:1] in _BULLET_STARTS or bottom[:1] in _QUOTE_STARTS:
        return True
    if bottom[:1] == "(":
        return True
    return _short_centred_heading(upper, lower, config)


def _can_continue(upper: TextObservation, lower: TextObservation, config: BlockConfig) -> bool:
    if not has_letters(upper.text) or not has_letters(lower.text):
        return False
    if is_value_like(upper.text) or is_value_like(lower.text):
        return False
    upper_height = max(1.0, upper.box.height)
    lower_height = max(1.0, lower.box.height)
    ratio = max(upper_height, lower_height) / min(upper_height, lower_height)
    if ratio > config.max_height_ratio:
        return False
    gap = lower.box.y - upper.box.y1
    if gap < config.min_gap_pt:
        return False
    if gap > max(3.5, config.max_gap_ratio * max(upper_height, lower_height)):
        return False
    if not _horizontally_continuous(upper.box, lower.box, config):
        return False
    if _strong_continuation(upper, lower, config):
        return True
    top = upper.text.rstrip()
    bottom = lower.text.lstrip()
    if not bottom[:1].islower():
        return False
    if len(top.split()) < 2 or len(bottom.split()) < 2:
        return False
    return gap <= _WEAK_GAP_RATIO * max(upper_height, lower_height)


def _make_block(lines: list[TextObservation], index: int) -> TextBlock:
    boxes = [line.box for line in lines]
    x0 = min(box.x for box in boxes)
    y0 = min(box.y for box in boxes)
    x1 = max(box.x1 for box in boxes)
    y1 = max(box.y1 for box in boxes)
    return TextBlock(
        id=lines[-1].id,
        page_index=lines[0].page_index,
        index=index,
        text=display_text([line.text for line in lines]),
        box=Box(x0, y0, x1 - x0, y1 - y0),
        confidence=min(line.confidence for line in lines),
        source=lines[0].source,
        lines=tuple(lines),
    )


def build_blocks(
    observations: Iterable[TextObservation], config: BlockConfig | None = None
) -> list[TextBlock]:
    """Group text lines per page into caption blocks, deterministically."""
    config = config or BlockConfig()
    by_page: dict[int, list[TextObservation]] = {}
    for observation in observations:
        if not observation.text.strip():
            continue
        by_page.setdefault(observation.page_index, []).append(observation)
    blocks: list[TextBlock] = []
    for page_index in sorted(by_page):
        ordered = sorted(
            by_page[page_index],
            key=lambda item: (round(item.box.y, 3), round(item.box.x, 3), item.id),
        )
        chains: list[list[TextObservation]] = []
        for line in ordered:
            best_index = None
            best_key = None
            for chain_index, chain in enumerate(chains):
                if not _can_continue(chain[-1], line, config):
                    continue
                gap = line.box.y - chain[-1].box.y1
                key = (
                    round(gap, 3),
                    -round(_overlap_ratio(chain[-1].box, line.box), 3),
                    round(chain[-1].box.y1, 3),
                    chain[-1].id,
                )
                if best_key is None or key < best_key:
                    best_key = key
                    best_index = chain_index
            if best_index is None:
                chains.append([line])
            else:
                chains[best_index].append(line)
        chains.sort(key=lambda chain: (round(chain[0].box.y, 3), round(chain[0].box.x, 3), chain[-1].id))
        for index, chain in enumerate(chains):
            blocks.append(_make_block(chain, index))
    return blocks
