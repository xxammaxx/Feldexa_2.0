"""Shared dataclasses and geometry/text helpers for the recognition lab."""
from __future__ import annotations
from dataclasses import dataclass, field
from typing import Any, Iterable
import math
import re
import unicodedata

@dataclass(frozen=True)
class Box:
    x: float
    y: float
    width: float
    height: float
    @property
    def x1(self) -> float: return self.x + self.width
    @property
    def y1(self) -> float: return self.y + self.height
    @property
    def cx(self) -> float: return self.x + self.width / 2
    @property
    def cy(self) -> float: return self.y + self.height / 2
    def intersection(self, other: "Box") -> float:
        w = min(self.x1, other.x1) - max(self.x, other.x)
        h = min(self.y1, other.y1) - max(self.y, other.y)
        return max(0.0, w) * max(0.0, h)
    def iou(self, other: "Box") -> float:
        inter = self.intersection(other)
        union = self.width * self.height + other.width * other.height - inter
        return inter / union if union > 0 else 0.0
    def center_distance(self, other: "Box") -> float:
        return math.hypot(self.cx - other.cx, self.cy - other.cy)

@dataclass
class OcrWord:
    text: str
    box: Box
    confidence: float = 0.0

@dataclass
class OcrLine:
    text: str
    box: Box
    confidence: float = 0.0
    words: list[OcrWord] = field(default_factory=list)

@dataclass
class Suggestion:
    id: str
    page_index: int
    box: Box
    field_type: str
    label_text: str | None
    confidence: float = 0.0
    evidence: dict[str, Any] = field(default_factory=dict)

@dataclass
class GtField:
    id: str
    page_index: int
    box: Box
    field_type: str
    label: str | None
    label_required: bool
    label_verification: str = "none"
    verification: str = "unverified"
    group: str | None = None

@dataclass
class PageInfo:
    index: int
    width: float
    height: float

@dataclass
class RunDocument:
    suite_id: str
    pages: list[PageInfo]
    suggestions: list[Suggestion]
    ocr_lines: list[OcrLine]

@dataclass
class GtDocument:
    suite_id: str
    family: str
    split: str
    source_sha256: str
    pages: list[PageInfo]
    fields: list[GtField]

_TYPE_MAP = {
    "text": "text", "number": "number", "date": "date", "checkbox": "checkbox",
    "multiline": "multiline", "signature": "signature",
    "radio": "checkbox", "choice": "text",
}

def map_type(value: str) -> str:
    return _TYPE_MAP.get(value, value)

def normalize_label(text: str | None) -> str:
    """Deterministic label normalization; never used to alter raw evidence."""
    if text is None:
        return ""
    value = unicodedata.normalize("NFKC", text).casefold()
    value = value.replace("ß", "ss").replace("ä", "ae").replace("ö", "oe").replace("ü", "ue")
    value = re.sub(r"[\s\u00a0]+", " ", value)
    value = re.sub(r"[‐-―\-–—/_,;:().\[\]{}]+", " ", value)
    return re.sub(r"\s+", " ", value).strip()

def exact_label(text: str | None) -> str:
    if text is None:
        return ""
    return re.sub(r"\s+", " ", text).strip()

def match_by_iou(gt_fields: Iterable[GtField], suggestions: Iterable[Suggestion], threshold: float = 0.5):
    """Deterministic greedy 1:1 matching by IoU, then centre distance."""
    gts = list(gt_fields); preds = list(suggestions)
    candidates = []
    for gi, g in enumerate(gts):
        for pi, p in enumerate(preds):
            if g.page_index != p.page_index:
                continue
            score = g.box.iou(p.box)
            if score >= threshold:
                candidates.append((-score, g.page_index, gi, pi))
    candidates.sort()
    used_g, used_p, pairs = set(), set(), []
    for neg_iou, _page, gi, pi in candidates:
        if gi in used_g or pi in used_p:
            continue
        used_g.add(gi); used_p.add(pi); pairs.append((gi, pi, -neg_iou))
    return pairs
