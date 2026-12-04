"""Primary-document geometry for the field-geometry research prototype.

The module reads only the host-local PDF (MuPDF trace XML and the poppler text
layer). It produces page-sized rule boxes, text word boxes and page metadata in
display points (top-left origin), the coordinate space the recognition pipeline
uses. It never reads product predictions.

The output is deterministic for one PDF + tool version. Everything is rounded
to 1/64 pt so two runs on the same host compare byte-identically.
"""
from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable

from html.parser import HTMLParser

__all__ = [
    "Rule",
    "Word",
    "PageGeometry",
    "PdfGeometry",
    "extract_pdf_geometry",
    "parse_trace",
    "parse_text_layer",
]

_COORD_RE = re.compile(r'\b(?:x|y)="(-?[0-9.]+)"')
_PATH_RE = re.compile(
    r"<(fill_path|stroke_path)\b([^>]*)>(.*?)</\1>", re.DOTALL
)
_TRANSFORM_RE = re.compile(
    r'transform="([-0-9.eE]+) ([-0-9.eE]+) ([-0-9.eE]+) '
    r'([-0-9.eE]+) ([-0-9.eE]+) ([-0-9.eE]+)"'
)
_COLOR_RE = re.compile(r'\bcolor="([^"]+)"')
_LINEWIDTH_RE = re.compile(r'\blinewidth="([0-9.]+)"')
_PAGE_RE = re.compile(r'<page\b([^>]*)>(.*?)</page>', re.DOTALL)
_MEDIABOX_RE = re.compile(r'mediabox="([-0-9. ]+)"')

_MAX_PATH_AREA_FRACTION = 0.8
_ROUND = 1.0 / 64.0


def _r(value: float) -> float:
    return round(value / _ROUND) * _ROUND


@dataclass(frozen=True)
class Rule:
    """One drawn path bounding box in display points."""

    x0: float
    y0: float
    x1: float
    y1: float
    kind: str  # "fill" | "stroke"
    width: float = 0.0
    color: str = "0"
    light: bool = False

    @property
    def width_pt(self) -> float:
        return self.x1 - self.x0

    @property
    def height_pt(self) -> float:
        return self.y1 - self.y0

    @property
    def is_horizontal(self) -> bool:
        return self.height_pt <= 2.0 and self.width_pt >= 4.0

    @property
    def is_vertical(self) -> bool:
        return self.width_pt <= 2.0 and self.height_pt >= 4.0

    @property
    def is_square(self) -> bool:
        return (
            self.kind == "stroke"
            and 3.0 <= self.width_pt <= 14.0
            and 3.0 <= self.height_pt <= 14.0
            and max(self.width_pt, self.height_pt)
            / max(1e-9, min(self.width_pt, self.height_pt))
            <= 1.5
        )

    def as_tuple(self) -> tuple[float, float, float, float]:
        return (self.x0, self.y0, self.x1 - self.x0, self.y1 - self.y0)


@dataclass(frozen=True)
class Word:
    """One printed word box in display points."""

    x0: float
    y0: float
    x1: float
    y1: float
    text: str

    def as_tuple(self) -> tuple[float, float, float, float]:
        return (self.x0, self.y0, self.x1 - self.x0, self.y1 - self.y0)


@dataclass
class PageGeometry:
    """Rules and printed words on one page."""

    index: int
    width_pt: float
    height_pt: float
    rules: list[Rule] = field(default_factory=list)
    words: list[Word] = field(default_factory=list)

    def horizontal_rules(self) -> list[Rule]:
        return [r for r in self.rules if r.is_horizontal]

    def vertical_rules(self) -> list[Rule]:
        return [r for r in self.rules if r.is_vertical]

    def stroke_squares(self) -> list[Rule]:
        return [r for r in self.rules if r.is_square]


@dataclass
class PdfGeometry:
    """All measured pages of one PDF."""

    path: Path
    pages: list[PageGeometry]

    def __len__(self) -> int:
        return len(self.pages)


def _run(command: list[str]) -> str:
    completed = subprocess.run(
        command, capture_output=True, text=True, encoding="utf-8", errors="replace"
    )
    if completed.returncode != 0:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise RuntimeError(f"{' '.join(command[:3])} failed: {detail[:300]}")
    return completed.stdout


def _page_height(raw: str) -> float:
    match = _MEDIABOX_RE.search(raw or "")
    if not match:
        raise ValueError("page without mediabox")
    values = [float(v) for v in match.group(1).split()]
    return values[3] - values[1]


def parse_trace(trace_xml: str) -> list[PageGeometry]:
    """Parse MuPDF trace XML into per-page rules.

    Polyline/curve control points are used to build a conservative bounding
    box. Light filled backgrounds (``color`` above 0.5) are dropped: they are
    page decoration, not printed rules.
    """
    pages: list[PageGeometry] = []
    matches = list(_PAGE_RE.finditer(trace_xml))
    for page_index, match in enumerate(matches):
        values = [float(v) for v in _MEDIABOX_RE.search(match.group(1)).group(1).split()]
        height = values[3] - values[1]
        body = match.group(2)
        page = PageGeometry(index=page_index, width_pt=_r(values[2] - values[0]), height_pt=height)
        for path_match in _PATH_RE.finditer(body):
            kind = "fill" if path_match.group(1) == "fill_path" else "stroke"
            attrs = path_match.group(2)
            points = [
                (float(x), float(y))
                for x, y in re.findall(
                    r'<(?:moveto|lineto)\b[^>]*x="([-0-9.]+)"[^>]*y="([-0-9.]+)"',
                    path_match.group(3),
                )
            ]
            if not points:
                continue
            transform = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
            tmatch = _TRANSFORM_RE.search(attrs)
            if tmatch:
                transform = tuple(float(v) for v in tmatch.groups())  # type: ignore[assignment]
            a, b, c, d, e, f = transform
            xs: list[float] = []
            ys: list[float] = []
            for x, y in points:
                xs.append(a * x + c * y + e)
                ys.append(b * x + d * y + f)
            x0, x1 = min(xs), max(xs)
            y0, y1 = min(ys), max(ys)
            color_match = _COLOR_RE.search(attrs)
            color = color_match.group(1) if color_match else "0"
            try:
                if color.startswith("."):
                    gray = float("0" + color)
                else:
                    gray = float(color)
            except ValueError:
                gray = 0.0
            light = kind == "fill" and gray > 0.5
            width_match = _LINEWIDTH_RE.search(attrs)
            width = float(width_match.group(1)) if width_match else 0.0
            page.rules.append(
                Rule(
                    x0=_r(x0),
                    y0=_r(y0),
                    x1=_r(x1),
                    y1=_r(y1),
                    kind=kind,
                    width=width,
                    color=color,
                    light=light,
                )
            )
        pages.append(page)
    return pages


class _TextLayerParser(HTMLParser):
    """Tolerant parser for poppler ``-bbox-layout`` output.

    Some authority PDFs embed a control character in a word; a strict XML
    parser rejects the whole page. The layout tags are plain HTML, so only
    ``page`` and ``word`` boundaries and their attributes are read.
    """

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.pages: list[list[Word]] = []
        self._current: list[Word] | None = None
        self._word_attrs: dict[str, str] | None = None
        self._word_text: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        values = {key.lower(): (value or "") for key, value in attrs}
        if tag == "page":
            self._current = []
            self.pages.append(self._current)
        elif tag == "word":
            self._word_attrs = values
            self._word_text = []

    def handle_data(self, data: str) -> None:
        if self._word_attrs is not None:
            self._word_text.append(data)

    def handle_endtag(self, tag: str) -> None:
        if tag == "word" and self._word_attrs is not None and self._current is not None:
            attrs = self._word_attrs
            try:
                self._current.append(
                    Word(
                        x0=_r(float(attrs["xmin"])),
                        y0=_r(float(attrs["ymin"])),
                        x1=_r(float(attrs["xmax"])),
                        y1=_r(float(attrs["ymax"])),
                        text="".join(self._word_text).strip(),
                    )
                )
            except (KeyError, ValueError):
                pass
            self._word_attrs = None
            self._word_text = []


def parse_text_layer(html: str) -> list[list[Word]]:
    """Parse poppler ``pdftotext -bbox-layout`` HTML into per-page words."""
    parser = _TextLayerParser()
    parser.feed(html)
    parser.close()
    return parser.pages


def extract_pdf_geometry(pdf_path: str | Path) -> PdfGeometry:
    """Measure one PDF: rules from MuPDF trace, words from poppler."""
    pdf_path = Path(pdf_path)
    trace = _run(["mutool", "trace", str(pdf_path)])
    pages = parse_trace(trace)
    html = _run(["pdftotext", "-bbox-layout", str(pdf_path), "-"])
    words_by_page = parse_text_layer(html)
    for page in pages:
        if page.index < len(words_by_page):
            page.words = words_by_page[page.index]
        if page.width_pt <= 0 and page.words:
            page.width_pt = max(w.x1 for w in page.words)
    # A page's width is the mediabox width; read it from the page header again.
    for page_index, match in enumerate(_PAGE_RE.finditer(trace)):
        values = [float(v) for v in _MEDIABOX_RE.search(match.group(1)).group(1).split()]
        if page_index < len(pages):
            pages[page_index].width_pt = _r(values[2] - values[0])
    return PdfGeometry(path=pdf_path, pages=pages)
