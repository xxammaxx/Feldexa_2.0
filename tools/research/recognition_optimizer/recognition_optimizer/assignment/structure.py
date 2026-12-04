"""Page structure from reference geometry: ruled cells, rows and columns.

Rules come from ``extract_reference.py`` (``vectors.pages[].rects``); the
reference geometry contains no text, so this module is only about layout.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

from ..schema import Box

_HORIZONTAL_MAX_THICKNESS_PT = 2.0
_VERTICAL_MAX_THICKNESS_PT = 2.0
_MIN_RULE_LENGTH_PT = 12.0
_MERGE_POSITION_TOLERANCE_PT = 0.8
_MERGE_GAP_PT = 1.6
_CELL_SNAP_PT = 18.0


@dataclass(frozen=True)
class Rule:
    """Merged ruling segment; ``position`` is y for horizontal, x for vertical."""

    orientation: str  # "h" | "v"
    position: float
    start: float
    end: float


@dataclass(frozen=True)
class Cell:
    x: float
    y: float
    width: float
    height: float

    @property
    def x1(self) -> float: return self.x + self.width
    @property
    def y1(self) -> float: return self.y + self.height

    def as_box(self) -> Box:
        return Box(self.x, self.y, self.width, self.height)

    def contains(self, box: Box, tolerance: float = 1.0) -> bool:
        return (
            box.x >= self.x - tolerance
            and box.y >= self.y - tolerance
            and box.x1 <= self.x1 + tolerance
            and box.y1 <= self.y1 + tolerance
        )


def _merge(items: list[Rule]) -> list[Rule]:
    """Merge collinear, touching rule segments deterministically."""
    merged: list[Rule] = []
    for item in sorted(items, key=lambda r: (r.orientation, r.position, r.start, r.end)):
        for index, current in enumerate(merged):
            if (
                current.orientation == item.orientation
                and abs(current.position - item.position) <= _MERGE_POSITION_TOLERANCE_PT
                and item.start <= current.end + _MERGE_GAP_PT
                and item.end >= current.start - _MERGE_GAP_PT
            ):
                merged[index] = Rule(
                    current.orientation,
                    current.position,
                    min(current.start, item.start),
                    max(current.end, item.end),
                )
                break
        else:
            merged.append(item)
    return merged


def rules_from_reference(reference: dict, page_index: int) -> list[Rule]:
    """Build merged horizontal/vertical rules for a 0-based page index."""
    pages = reference.get("vectors", {}).get("pages", [])
    page = next((item for item in pages if int(item.get("page", -1)) == page_index + 1), None)
    if page is None:
        return []
    items: list[Rule] = []
    for rect in page.get("rects", []):
        bbox = rect.get("bbox")
        if not isinstance(bbox, list) or len(bbox) != 4:
            continue
        x0, y0, x1, y1 = (float(value) for value in bbox)
        width = x1 - x0
        height = y1 - y0
        if height <= _HORIZONTAL_MAX_THICKNESS_PT and width >= _MIN_RULE_LENGTH_PT:
            items.append(Rule("h", (y0 + y1) / 2.0, x0, x1))
        elif width <= _VERTICAL_MAX_THICKNESS_PT and height >= _MIN_RULE_LENGTH_PT:
            items.append(Rule("v", (x0 + x1) / 2.0, y0, y1))
    return _merge(items)


class PageStructure:
    """Ruled-layout queries for one page."""

    def __init__(self, rules: Iterable[Rule]):
        self.rules = list(rules)
        self.horizontal = [rule for rule in self.rules if rule.orientation == "h"]
        self.vertical = [rule for rule in self.rules if rule.orientation == "v"]
        self._cell_cache: dict[tuple[float, float, float, float], Cell | None] = {}

    # -- rule helpers -----------------------------------------------------
    def _nearest(self, rules: list[Rule], position: float, *, below: bool) -> Rule | None:
        candidates = [
            rule
            for rule in rules
            if (rule.position >= position if below else rule.position <= position)
        ]
        if not candidates:
            return None
        return min(candidates, key=lambda rule: abs(rule.position - position))

    def rule_between_boxes(self, upper: Box, lower: Box) -> bool:
        """True when a horizontal rule spans the gap between two stacked boxes."""
        if lower.y < upper.y:
            upper, lower = lower, upper
        left = max(upper.x, lower.x)
        right = min(upper.x1, lower.x1)
        if right <= left:
            return False
        span = right - left
        for rule in self.horizontal:
            if not (upper.y1 - 2.0 < rule.position < lower.y - 1.0):
                continue
            covered = min(rule.end, right) - max(rule.start, left)
            if covered >= 0.6 * span:
                return True
        return False

    def rule_between_side_boxes(self, left_box: Box, right_box: Box) -> bool:
        if right_box.x < left_box.x:
            left_box, right_box = right_box, left_box
        top = max(left_box.y, right_box.y)
        bottom = min(left_box.y1, right_box.y1)
        if bottom <= top:
            return False
        span = bottom - top
        for rule in self.vertical:
            if not (left_box.x1 - 2.0 < rule.position < right_box.x - 1.0):
                continue
            covered = min(rule.end, bottom) - max(rule.start, top)
            if covered >= 0.6 * span:
                return True
        return False

    # -- cells ------------------------------------------------------------
    def cell_for(self, box: Box, snap: float = _CELL_SNAP_PT) -> Cell | None:
        key = (round(box.x, 2), round(box.y, 2), round(box.width, 2), round(box.height, 2))
        if key in self._cell_cache:
            return self._cell_cache[key]
        left = [
            rule for rule in self.vertical
            if rule.position <= box.x + 2.0 and rule.position >= box.x - snap
        ]
        right = [
            rule for rule in self.vertical
            if rule.position >= box.x1 - 2.0 and rule.position <= box.x1 + snap
        ]
        top = [
            rule for rule in self.horizontal
            if rule.position <= box.y + 2.0 and rule.position >= box.y - snap
        ]
        bottom = [
            rule for rule in self.horizontal
            if rule.position >= box.y1 - 2.0 and rule.position <= box.y1 + snap
        ]
        if not (left and right and top and bottom):
            self._cell_cache[key] = None
            return None
        cell = Cell(
            max(rule.position for rule in left),
            max(rule.position for rule in top),
            min(rule.position for rule in right) - max(rule.position for rule in left),
            min(rule.position for rule in bottom) - max(rule.position for rule in top),
        )
        if cell.width <= 2.0 or cell.height <= 2.0:
            self._cell_cache[key] = None
            return None
        self._cell_cache[key] = cell
        return cell

    @staticmethod
    def same_column(first: Cell, second: Cell) -> bool:
        overlap = min(first.x1, second.x1) - max(first.x, second.x)
        narrower = min(first.width, second.width)
        if narrower <= 0:
            return False
        return (
            overlap >= 0.85 * narrower
            or (abs(first.x - second.x) <= 2.0 and abs(first.x1 - second.x1) <= 2.0)
        )

    @staticmethod
    def cells_apart(first: Cell, second: Cell) -> int:
        """Number of stacked cells between two cells (0 = adjacent)."""
        if second.y >= first.y1:
            distance = second.y - first.y1
        elif first.y >= second.y1:
            distance = first.y - second.y1
        else:
            return 0
        return max(0, int(round(distance / 20.0)))
