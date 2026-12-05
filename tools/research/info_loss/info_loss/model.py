"""Shared document primitives for digital PDFs, scans and photos.

The model separates *evidence* from *interpretation*:

* a digital PDF page carries the producer's own text layer, vector paths and
  AcroForm widgets;
* a scanned or photographed page carries raster pixels and OCR words only.

Both page kinds expose the same geometry types and the same text-line shape, so
a downstream consumer can interpret labels, reading order or field candidates
without branching on the source. The source kind is kept because it changes what
a consumer may trust: OCR text is evidence with a confidence and a box, while a
PDF text layer is the producer's characters and has no OCR confidence.

This module is a lab model. It does not read files, call OCR or change the
product pipeline.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterable, Literal, Sequence


class PrimitiveError(ValueError):
    """A primitive record is internally inconsistent."""


@dataclass(frozen=True)
class Rect:
    """Axis-aligned rectangle in page-display points (top-left, y down)."""

    x: float
    y: float
    width: float
    height: float

    def __post_init__(self) -> None:
        if self.width < 0 or self.height < 0:
            raise PrimitiveError("rect width and height must be non-negative")

    @property
    def right(self) -> float:
        return self.x + self.width

    @property
    def bottom(self) -> float:
        return self.y + self.height

    @property
    def area(self) -> float:
        return self.width * self.height

    def intersection_area(self, other: "Rect") -> float:
        x0 = max(self.x, other.x)
        y0 = max(self.y, other.y)
        x1 = min(self.right, other.right)
        y1 = min(self.bottom, other.bottom)
        return max(0.0, x1 - x0) * max(0.0, y1 - y0)

    def overlap_fraction(self, other: "Rect") -> float:
        """Fraction of this rectangle covered by ``other``."""
        if self.area <= 0:
            return 0.0
        return self.intersection_area(other) / self.area

    def union(self, other: "Rect") -> "Rect":
        x0 = min(self.x, other.x)
        y0 = min(self.y, other.y)
        x1 = max(self.right, other.right)
        y1 = max(self.bottom, other.bottom)
        return Rect(x0, y0, x1 - x0, y1 - y0)


@dataclass(frozen=True)
class TextChar:
    """One text-layer character with its quad and baseline origin."""

    char: str
    rect: Rect
    baseline_x: float
    baseline_y: float
    font_name: str | None = None
    font_size_pt: float | None = None
    color: str | None = None
    source: str = "pdf-text-layer"


@dataclass(frozen=True)
class TextToken:
    """One word-level box: a PDF text-layer word or one OCR word.

    Tokens are the common currency for label geometry. A PDF text-layer token
    has no OCR confidence; an OCR token carries 0..1 confidence.
    """

    text: str
    rect: Rect
    source: Literal["pdf-text-layer", "ocr"]
    confidence: float | None = None
    line_index: int = 0
    order: int = 0

    def __post_init__(self) -> None:
        if self.source not in ("pdf-text-layer", "ocr"):
            raise PrimitiveError(f"unknown token source {self.source!r}")
        if self.source == "ocr" and self.confidence is not None:
            if not 0.0 <= self.confidence <= 1.0:
                raise PrimitiveError("OCR confidence must be in 0..1")


@dataclass(frozen=True)
class TextLine:
    """One text line from a PDF text layer or from OCR.

    ``chars`` is empty for OCR. ``confidence`` is ``None`` for a PDF text layer
    and 0..1 for OCR. ``reading_order`` is a deterministic page-local index.
    """

    text: str
    rect: Rect
    source: Literal["pdf-text-layer", "ocr"]
    reading_order: int = 0
    font_name: str | None = None
    font_size_pt: float | None = None
    baseline_x: float | None = None
    baseline_y: float | None = None
    confidence: float | None = None
    chars: tuple[TextChar, ...] = field(default_factory=tuple)

    def __post_init__(self) -> None:
        if self.source not in ("pdf-text-layer", "ocr"):
            raise PrimitiveError(f"unknown text source {self.source!r}")
        if self.source == "ocr" and self.confidence is not None:
            if not 0.0 <= self.confidence <= 1.0:
                raise PrimitiveError("OCR confidence must be in 0..1")

    @property
    def words(self) -> tuple[str, ...]:
        return tuple(part for part in self.text.split() if part)


@dataclass(frozen=True)
class VectorPath:
    """A stroked or filled path from a PDF content stream.

    ``points`` are in page-display points. ``line_width_pt`` is only meaningful
    for strokes. ``dash`` is the PDF dash array when the producer exposes it;
    MuPDF's trace output does not, so it stays ``None`` there.
    """

    kind: Literal["stroke", "fill"]
    rect: Rect
    point_count: int
    closed: bool = False
    line_width_pt: float | None = None
    color: str | None = None
    dash: tuple[float, ...] | None = None
    source: str = "pdf-vector"
    order: int = 0


@dataclass(frozen=True)
class Widget:
    """A native AcroForm widget or field annotation."""

    page_index: int
    field_name: str
    rect: Rect | None
    field_type: str | None = None
    tooltip: str | None = None
    parent_name: str | None = None
    field_flags: int | None = None
    annotation_flags: int | None = None
    has_calculation_action: bool = False
    source: str = "acroform"

    @property
    def has_tooltip(self) -> bool:
        return bool(self.tooltip)


@dataclass(frozen=True)
class PagePrimitives:
    """One page of evidence in the shared model."""

    page_index: int
    width_pt: float
    height_pt: float
    rotation: int
    source_kind: Literal["digital-pdf", "raster"]
    text_lines: tuple[TextLine, ...] = field(default_factory=tuple)
    tokens: tuple[TextToken, ...] = field(default_factory=tuple)
    vector_paths: tuple[VectorPath, ...] = field(default_factory=tuple)
    widgets: tuple[Widget, ...] = field(default_factory=tuple)
    raster_width_px: int | None = None
    raster_height_px: int | None = None
    dpi: float | None = None
    notes: tuple[str, ...] = field(default_factory=tuple)

    def __post_init__(self) -> None:
        if self.source_kind not in ("digital-pdf", "raster"):
            raise PrimitiveError(f"unknown source kind {self.source_kind!r}")
        if self.source_kind == "raster":
            if self.raster_width_px is None or self.raster_height_px is None:
                raise PrimitiveError("a raster page needs pixel dimensions")
            if self.widgets or self.vector_paths:
                raise PrimitiveError("a raster page must not carry PDF-only evidence")
        if self.source_kind == "digital-pdf":
            if any(line.source != "pdf-text-layer" for line in self.text_lines):
                raise PrimitiveError("digital page text must come from the text layer")
            if any(token.source != "pdf-text-layer" for token in self.tokens):
                raise PrimitiveError("digital page tokens must come from the text layer")
        else:
            if any(line.source != "ocr" for line in self.text_lines):
                raise PrimitiveError("raster page text must come from OCR")
            if any(token.source != "ocr" for token in self.tokens):
                raise PrimitiveError("raster page tokens must come from OCR")

    @property
    def words(self) -> tuple[str, ...]:
        return tuple(word for line in self.text_lines for word in line.words)


@dataclass(frozen=True)
class DocumentPrimitives:
    """A complete document in the shared model."""

    document_id: str
    source_sha256: str | None
    page_count: int
    pages: tuple[PagePrimitives, ...]
    has_tagged_structure: bool = False
    has_xfa: bool = False
    has_acroform: bool = False
    language: str | None = None
    notes: tuple[str, ...] = field(default_factory=tuple)

    def __post_init__(self) -> None:
        if self.page_count != len(self.pages):
            raise PrimitiveError("page_count does not match pages")
        for index, page in enumerate(self.pages):
            if page.page_index != index:
                raise PrimitiveError("page indices must be contiguous from zero")

    @property
    def is_digital(self) -> bool:
        return all(page.source_kind == "digital-pdf" for page in self.pages)

    @property
    def is_raster(self) -> bool:
        return all(page.source_kind == "raster" for page in self.pages)


def words_in_rect(page: PagePrimitives, rect: Rect) -> tuple[str, ...]:
    """Words whose line box has at least half of its own area inside ``rect``."""
    out: list[str] = []
    for line in page.text_lines:
        if line.rect.area > 0 and line.rect.overlap_fraction(rect) >= 0.5:
            out.extend(line.words)
    return tuple(out)


def lines_in_rect(page: PagePrimitives, rect: Rect) -> tuple[TextLine, ...]:
    return tuple(
        line
        for line in page.text_lines
        if line.rect.area > 0 and line.rect.overlap_fraction(rect) >= 0.5
    )


def tokens_in_rect(page: PagePrimitives, rect: Rect, *, min_fraction: float = 0.5) -> tuple[TextToken, ...]:
    """Tokens whose own box has at least ``min_fraction`` inside ``rect``."""
    return tuple(
        token
        for token in page.tokens
        if token.rect.area > 0 and token.rect.overlap_fraction(rect) >= min_fraction
    )
