#!/usr/bin/env python3
"""Extract reference geometry from an official German authority-form PDF.

The extractor is intentionally read-only and metadata-only: it emits counts,
coordinates and style statistics, but never document text. It is a measurement
tool for the FEX-DE corpus, not a recognition pipeline, and it does not feed
the productive raster path.

Where the source PDF provides them, the output contains:

* PDF metadata (page count, page size, rotation, PDF version, encryption);
* AcroForm widgets and field names/types, with empty/default classification but
  never raw field values;
* vector rectangles, stroke widths, backgrounds, writing baselines and groups
  from MuPDF's trace XML;
* text-line coordinates, font sizes and text colours from MuPDF's structured
  text XML;
* WCAG contrast ratios for the observed colours;
* the matching corpus manifest entry when ``--manifest`` is supplied.

Coordinates are in page-display space (PDF points, top-left origin), matching
the recognition pipeline's geometry. No text is printed or stored.

Requirements on the host: ``pdfinfo`` (poppler-utils), ``qpdf`` and ``mutool``
(MuPDF tools).

Usage:
    python3 tools/corpus/fex-de/extract_reference.py \\
        --pdf /path/to/form.pdf \\
        --output /tmp/form-extraction.json \\
        [--manifest tools/corpus/fex-de/manifest.json]

Exit codes:
    0  extraction succeeded
    1  extraction failed
    2  usage error or a required host tool is unavailable
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from html.parser import HTMLParser
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fex_de_common import (  # noqa: E402  (path bootstrap for script/test use)
    CalculationProbeError,
    classify_field_value,
    field_calculation_action,
    is_calculate_action,
    is_numeric_zero,
)

SCHEMA_VERSION = "1.0.0"
REQUIRED_TOOLS = ("pdfinfo", "qpdf", "mutool")
MIN_WRITING_LINE_PT = 20.0
MAX_WRITING_LINE_WIDTH_PT = 1.5
BACKGROUND_COVERAGE = 0.5


class ExtractionError(Exception):
    """The PDF could not be measured consistently."""


class ToolUnavailable(Exception):
    """A required host tool is missing."""


def _run(
    command: list[str], *, accept_warning: bool = False
) -> subprocess.CompletedProcess[str]:
    completed = subprocess.run(command, capture_output=True, text=True)
    allowed = (0, 3) if accept_warning else (0,)
    if completed.returncode not in allowed:
        detail = completed.stderr.strip() or completed.stdout.strip()
        raise ExtractionError(
            f"{' '.join(command[:3])} failed: {detail[:400]}"
        )
    return completed


_TRACE_TAGS = frozenset(
    {
        "document",
        "page",
        "group",
        "fill_path",
        "stroke_path",
        "fill_text",
        "stroke_text",
        "moveto",
        "lineto",
        "curveto",
        "closepath",
    }
)


class _Element:
    """Minimal ElementTree-like node used for tolerant MuPDF trace parsing."""

    __slots__ = ("tag", "attrib", "children")

    def __init__(self, tag: str, attrib: dict[str, str]) -> None:
        self.tag = tag
        self.attrib = attrib
        self.children: list["_Element"] = []

    def get(self, key: str, default: str | None = None) -> str | None:
        return self.attrib.get(key, default)

    def __iter__(self):
        return iter(self.children)

    def iter(self, tag: str | None = None):
        if tag is None or self.tag == tag:
            yield self
        for child in self.children:
            yield from child.iter(tag)

    def findall(self, tag: str) -> list["_Element"]:
        return [child for child in self.children if child.tag == tag]


class _TraceHTMLParser(HTMLParser):
    """Tolerant trace parser.

    MuPDF writes actual-text metadata verbatim; some PDFs embed an unescaped
    XML document inside a ``<metatext txt="...">`` attribute. A strict XML
    parser and any quote heuristic fail on that metadata. HTMLParser recovers
    the real element structure, and only known geometry tags are retained, so
    the malformed text attribute is ignored without losing vector paths.
    """

    def __init__(self) -> None:
        super().__init__(convert_charrefs=False)
        self.root = _Element("document", {})
        self.stack: list[tuple[str, _Element | None]] = [("document", self.root)]

    def _parent(self) -> _Element:
        for _tag, node in reversed(self.stack):
            if node is not None:
                return node
        return self.root

    def handle_starttag(
        self, tag: str, attrs: list[tuple[str, str | None]]
    ) -> None:
        node = (
            _Element(tag, {key: value or "" for key, value in attrs})
            if tag in _TRACE_TAGS
            else None
        )
        if node is not None:
            self._parent().children.append(node)
        self.stack.append((tag, node))

    def handle_startendtag(
        self, tag: str, attrs: list[tuple[str, str | None]]
    ) -> None:
        node = (
            _Element(tag, {key: value or "" for key, value in attrs})
            if tag in _TRACE_TAGS
            else None
        )
        if node is not None:
            self._parent().children.append(node)

    def handle_endtag(self, tag: str) -> None:
        for index in range(len(self.stack) - 1, 0, -1):
            if self.stack[index][0] == tag:
                del self.stack[index:]
                return


def _trace_root(xml_text: str) -> _Element:
    parser = _TraceHTMLParser()
    parser.feed(xml_text)
    parser.close()
    return parser.root


def _parse_stext_json(data: bytes) -> dict[str, Any]:
    """Parse MuPDF's JSON structured-text output without retaining text."""
    payload = json.loads(data.decode("utf-8", errors="replace"))
    pages: list[dict[str, Any]] = []
    font_sizes: Counter[str] = Counter()
    total_lines = 0
    total_blocks = 0
    total_chars = 0
    for index, page in enumerate(payload.get("pages", []), start=1):
        lines: list[list[float]] = []
        blocks = page.get("blocks", [])
        fonts: Counter[str] = Counter()
        for block in blocks:
            for line in block.get("lines", []):
                text = str(line.get("text", ""))
                total_chars += len(text)
                if not text.strip():
                    continue
                bbox = line.get("bbox")
                if not isinstance(bbox, dict):
                    continue
                x = float(bbox.get("x", 0))
                y = float(bbox.get("y", 0))
                width = float(bbox.get("w", 0))
                height = float(bbox.get("h", 0))
                lines.append(
                    _round_bbox([x, y, x + width, y + height])
                )
                font = line.get("font")
                if isinstance(font, dict):
                    try:
                        size = float(font.get("size", 0))
                    except (TypeError, ValueError):
                        size = 0.0
                    if size > 0:
                        fonts[_format_number(size)] += 1
                        font_sizes[_format_number(size)] += 1
        lines.sort(key=lambda bbox: (bbox[1], bbox[0]))
        total_lines += len(lines)
        total_blocks += len(blocks)
        pages.append(
            {
                "page": index,
                "blockCount": len(blocks),
                "lineCount": len(lines),
                "fontSizes": dict(fonts),
                "lines": lines,
            }
        )
    return {
        "pageCount": len(pages),
        "pages": pages,
        "lineCount": total_lines,
        "blockCount": total_blocks,
        "charCount": total_chars,
        "fontSizes": dict(
            sorted(font_sizes.items(), key=lambda item: float(item[0]))
        ),
    }


def _format_number(value: float) -> str:
    text = f"{value:.4f}".rstrip("0").rstrip(".")
    return text if text not in ("", "-0") else "0"


def _round_bbox(values: list[float]) -> list[float]:
    return [round(value, 2) for value in values]


def _parse_bbox(value: str | None) -> list[float] | None:
    if not value:
        return None
    parts = value.split()
    if len(parts) != 4:
        return None
    try:
        return [float(part) for part in parts]
    except ValueError:
        return None


def _parse_pdfinfo(output: str) -> dict[str, Any]:
    def search(pattern: str, default: Any = None) -> Any:
        match = re.search(pattern, output, re.MULTILINE)
        return match.group(1) if match else default

    pages = search(r"^Pages:\s*(\d+)\s*$")
    if pages is None:
        raise ExtractionError("pdfinfo output has no Pages field")
    size = re.search(
        r"^Page size:\s*([\d.]+)\s*x\s*([\d.]+)\s*pts",
        output,
        re.MULTILINE,
    )
    return {
        "pageCount": int(pages),
        "widthPt": float(size.group(1)) if size else None,
        "heightPt": float(size.group(2)) if size else None,
        "pdfVersion": search(r"^PDF version:\s*([\d.]+)\s*$"),
        "rotation": int(search(r"^Page rot:\s*(\d+)\s*$", "0")),
        "encrypted": search(r"^Encrypted:\s*(\w+)\s*$", "unknown") == "yes",
    }


def _channel_luminance(channel: float) -> float:
    channel /= 255.0
    if channel <= 0.04045:
        return channel / 12.92
    return ((channel + 0.055) / 1.055) ** 2.4


def relative_luminance(rgb: tuple[int, int, int]) -> float:
    red, green, blue = (_channel_luminance(channel) for channel in rgb)
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


def contrast_ratio(
    first: tuple[int, int, int], second: tuple[int, int, int]
) -> float:
    light = max(relative_luminance(first), relative_luminance(second))
    dark = min(relative_luminance(first), relative_luminance(second))
    return round((light + 0.05) / (dark + 0.05), 2)


def _hex_color(rgb: tuple[int, int, int]) -> str:
    return "#" + "".join(f"{max(0, min(255, channel)):02x}" for channel in rgb)


def _color_from_trace(element: _Element) -> str | None:
    colorspace = element.get("colorspace", "")
    raw = element.get("color")
    if not raw:
        return None
    try:
        values = [float(part) for part in raw.split()]
    except ValueError:
        return None
    if colorspace == "DeviceGray" and len(values) == 1:
        channel = round(values[0] * 255)
        return _hex_color((channel, channel, channel))
    if colorspace == "DeviceRGB" and len(values) == 3:
        return _hex_color(
            tuple(round(value * 255) for value in values)  # type: ignore[arg-type]
        )
    if colorspace == "DeviceCMYK" and len(values) == 4:
        cyan, magenta, yellow, black = values
        return _hex_color(
            (
                round(255 * (1 - cyan) * (1 - black)),
                round(255 * (1 - magenta) * (1 - black)),
                round(255 * (1 - yellow) * (1 - black)),
            )
        )
    return None


def _hex_to_rgb(value: str) -> tuple[int, int, int]:
    return (
        int(value[1:3], 16),
        int(value[3:5], 16),
        int(value[5:7], 16),
    )


def _transform_points(
    element: _Element,
) -> tuple[list[tuple[float, float]], bool]:
    transform = element.get("transform", "1 0 0 1 0 0").split()
    if len(transform) != 6:
        return [], False
    try:
        a, b, c, d, e, f = (float(value) for value in transform)
    except ValueError:
        return [], False
    points: list[tuple[float, float]] = []
    linear_only = True
    for child in element:
        if child.tag in ("moveto", "lineto"):
            x = float(child.get("x", "0"))
            y = float(child.get("y", "0"))
            points.append((a * x + c * y + e, b * x + d * y + f))
        elif child.tag != "closepath":
            linear_only = False
    return points, linear_only


def _axis_aligned_rect(
    points: list[tuple[float, float]],
) -> tuple[float, float, float, float] | None:
    unique = {(round(x, 2), round(y, 2)) for x, y in points}
    if len(unique) < 4:
        return None
    xs = sorted({point[0] for point in unique})
    ys = sorted({point[1] for point in unique})
    if len(xs) != 2 or len(ys) != 2:
        return None
    x0, x1 = xs
    y0, y1 = ys
    if x1 <= x0 or y1 <= y0:
        return None
    return (x0, y0, x1, y1)


def _line_like(
    points: list[tuple[float, float]]
) -> tuple[float, float, float, float] | None:
    unique = {(round(x, 2), round(y, 2)) for x, y in points}
    if len(unique) != 2:
        return None
    (x0, y0), (x1, y1) = sorted(unique)
    if abs(y0 - y1) > 0.5 or x1 - x0 < MIN_WRITING_LINE_PT:
        return None
    return (x0, y0, x1, y1)


def _parse_trace(xml_text: str) -> dict[str, Any]:
    root = _trace_root(xml_text)
    pages: list[dict[str, Any]] = []
    vector_colors: Counter[str] = Counter()
    text_colors: Counter[str] = Counter()
    stroke_widths: Counter[str] = Counter()
    for page in root.iter("page"):
        page_number = int(page.get("number", str(len(pages) + 1)))
        mediabox = _parse_bbox(page.get("mediabox")) or [0.0, 0.0, 0.0, 0.0]
        width = mediabox[2] - mediabox[0]
        height = mediabox[3] - mediabox[1]
        page_width = abs(width) if width else 0.0
        page_height = abs(height) if height else 0.0
        page_area = page_width * page_height
        group_count = sum(1 for _ in page.iter("group"))
        path_count = 0
        rects: list[dict[str, Any]] = []
        writing_lines: list[dict[str, Any]] = []
        backgrounds: list[dict[str, Any]] = []
        page_widths: Counter[str] = Counter()
        for element in page.iter():
            if element.tag in ("fill_text", "stroke_text"):
                color = _color_from_trace(element)
                if color:
                    text_colors[color] += 1
                continue
            if element.tag not in ("stroke_path", "fill_path"):
                continue
            path_count += 1
            is_stroke = element.tag == "stroke_path"
            line_width = (
                float(element.get("linewidth", "0")) if is_stroke else None
            )
            if line_width is not None:
                page_widths[_format_number(line_width)] += 1
            color = _color_from_trace(element)
            if color:
                vector_colors[color] += 1
            points, linear_only = _transform_points(element)
            if not linear_only or not points:
                continue
            has_closepath = any(
                child.tag == "closepath" for child in element
            )
            if has_closepath:
                rect = _axis_aligned_rect(points)
                if rect:
                    x0, y0, x1, y1 = rect
                    item: dict[str, Any] = {
                        "bbox": _round_bbox([x0, y0, x1, y1]),
                        "kind": "stroke" if is_stroke else "fill",
                        "color": color,
                    }
                    if line_width is not None:
                        item["strokeWidth"] = round(line_width, 3)
                    rects.append(item)
                    rect_width = x1 - x0
                    rect_height = y1 - y0
                    if (
                        is_stroke
                        and line_width is not None
                        and line_width <= MAX_WRITING_LINE_WIDTH_PT
                        and rect_width >= MIN_WRITING_LINE_PT
                        and rect_height
                        <= max(MAX_WRITING_LINE_WIDTH_PT, line_width * 1.5)
                    ):
                        writing_lines.append(
                            {
                                "bbox": _round_bbox([x0, y0, x1, y1]),
                                "lineWidth": round(line_width, 3),
                            }
                        )
                    if not is_stroke and page_area > 0:
                        coverage = (rect_width * rect_height) / page_area
                        if coverage >= BACKGROUND_COVERAGE:
                            backgrounds.append(
                                {
                                    "bbox": _round_bbox([x0, y0, x1, y1]),
                                    "color": color,
                                    "coverage": round(coverage, 4),
                                }
                            )
            if not has_closepath and is_stroke and line_width is not None:
                line = _line_like(points)
                if line and line_width <= MAX_WRITING_LINE_WIDTH_PT:
                    writing_lines.append(
                        {
                            "bbox": _round_bbox(list(line)),
                            "lineWidth": round(line_width, 3),
                        }
                    )
        pages.append(
            {
                "page": page_number,
                "widthPt": round(page_width, 2),
                "heightPt": round(page_height, 2),
                "groupCount": group_count,
                "pathCount": path_count,
                "rectCount": len(rects),
                "writingLineCount": len(writing_lines),
                "strokeWidths": dict(
                    sorted(
                        page_widths.items(),
                        key=lambda item: float(item[0]),
                    )
                ),
                "backgrounds": backgrounds,
                "rects": rects,
                "writingLines": writing_lines,
            }
        )
        stroke_widths.update(page_widths)
    pages.sort(key=lambda item: item["page"])
    return {
        "pageCount": len(pages),
        "pages": pages,
        "rectCount": sum(page["rectCount"] for page in pages),
        "writingLineCount": sum(page["writingLineCount"] for page in pages),
        "groupCount": sum(page["groupCount"] for page in pages),
        "strokeWidths": dict(
            sorted(stroke_widths.items(), key=lambda item: float(item[0]))
        ),
        "vectorColors": vector_colors,
        "textColors": text_colors,
    }


def _summarize_acroform(
    fields: list[dict[str, Any]], pdf: Path
) -> dict[str, Any]:
    field_types: Counter[str] = Counter()
    kinds: Counter[str] = Counter()
    groups: Counter[str] = Counter()
    widgets: list[dict[str, Any]] = []
    for field in fields:
        field_type = str(field.get("fieldtype", "/unknown"))
        field_types[field_type] += 1
        name = str(field.get("fullname") or field.get("partialname") or "")
        top_group = name.split(".", 1)[0] if name else ""
        if top_group:
            groups[top_group] += 1
        verified = False
        if is_numeric_zero(field.get("value")):
            try:
                action = field_calculation_action(pdf, field)
            except CalculationProbeError as error:
                raise ExtractionError(
                    f"cannot inspect calculation action: {error}"
                ) from error
            verified = action is not None and is_calculate_action(action)
        kind = classify_field_value(field, calculated_zero_verified=verified)
        if kind:
            kinds[kind] += 1
        widget: dict[str, Any] = {
            "name": name,
            "type": field_type,
            "page": field.get("pageposfrom1"),
            "flags": field.get("fieldflags", 0),
            "hasValue": kind is not None,
            "checkbox": bool(field.get("ischeckbox")),
            "radio": bool(field.get("isradiobutton")),
            "choice": bool(field.get("ischoice")),
            "text": bool(field.get("istext")),
        }
        widgets.append(widget)
    return {
        "present": bool(fields),
        "fieldCount": len(fields),
        "filledFieldCount": sum(kinds.values()),
        "filledValueKinds": dict(sorted(kinds.items())),
        "fieldTypes": dict(sorted(field_types.items())),
        "groupCount": len(groups),
        "groups": dict(sorted(groups.items())),
        "widgets": widgets,
    }


def _manifest_entry(manifest_path: Path, sha256: str) -> dict[str, Any]:
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        raise ExtractionError(f"manifest is not JSON: {error}") from error
    for entry in manifest.get("entries", []):
        if entry.get("sha256") == sha256:
            return entry
    raise ExtractionError(
        f"PDF sha256 {sha256[:12]} is not in manifest {manifest_path.name}"
    )


def _collect_colors(
    vector_colors: Counter[str], text_colors: Counter[str]
) -> list[dict[str, Any]]:
    combined = vector_colors + text_colors
    result = []
    for color, count in combined.items():
        rgb = _hex_to_rgb(color)
        result.append(
            {
                "color": color,
                "count": count,
                "vectorCount": vector_colors.get(color, 0),
                "textCount": text_colors.get(color, 0),
                "contrastWhite": contrast_ratio(rgb, (255, 255, 255)),
                "contrastBlack": contrast_ratio(rgb, (0, 0, 0)),
            }
        )
    result.sort(key=lambda item: (-item["count"], item["color"]))
    return result


def extract(
    pdf: Path,
    *,
    manifest: Path | None = None,
    form_version: str | None = None,
) -> dict[str, Any]:
    for tool in REQUIRED_TOOLS:
        if not shutil.which(tool):
            raise ToolUnavailable(f"{tool} is required for extraction")
    data = pdf.read_bytes()
    sha256 = hashlib.sha256(data).hexdigest()
    info = _parse_pdfinfo(_run(["pdfinfo", str(pdf)]).stdout)
    if info["encrypted"]:
        raise ExtractionError("encrypted PDFs are not supported")

    acroform_output = _run(
        ["qpdf", "--json", "--json-key=acroform", str(pdf)],
        accept_warning=True,
    ).stdout
    try:
        acroform_payload = json.loads(acroform_output)
    except json.JSONDecodeError as error:
        raise ExtractionError(f"qpdf acroform output is not JSON: {error}") from error
    fields = acroform_payload.get("acroform", {}).get("fields", [])
    if not isinstance(fields, list):
        raise ExtractionError("qpdf acroform fields are not a list")

    corpus_entry = None
    if manifest is not None:
        corpus_entry = _manifest_entry(manifest, sha256)
        if form_version is None:
            form_version = str(corpus_entry.get("version", "")) or None

    with tempfile.TemporaryDirectory(prefix="fex-de-extract-") as directory:
        trace_path = Path(directory) / "trace.xml"
        stext_path = Path(directory) / "stext.json"
        _run(["mutool", "draw", "-F", "trace", "-o", str(trace_path), str(pdf)])
        _run(
            [
                "mutool",
                "draw",
                "-F",
                "stext.json",
                "-o",
                str(stext_path),
                str(pdf),
            ]
        )
        trace = _parse_trace(
            trace_path.read_bytes().decode("utf-8", errors="replace")
        )
        text = _parse_stext_json(stext_path.read_bytes())

    if trace["pageCount"] != info["pageCount"]:
        raise ExtractionError(
            f"mutool trace pages={trace['pageCount']} but pdfinfo "
            f"pages={info['pageCount']}"
        )
    if text["pageCount"] != info["pageCount"]:
        raise ExtractionError(
            f"mutool stext pages={text['pageCount']} but pdfinfo "
            f"pages={info['pageCount']}"
        )

    vector_colors = trace.pop("vectorColors")
    text_colors = trace.pop("textColors")
    backgrounds = [
        background
        for page in trace["pages"]
        for background in page["backgrounds"]
    ]
    acroform = _summarize_acroform(fields, pdf)

    pdf_metadata: dict[str, Any] = {
        "sha256": sha256,
        "sizeBytes": len(data),
        "pdfVersion": info["pdfVersion"],
        "pageCount": info["pageCount"],
        "pageSize": {
            "widthPt": round(info["widthPt"], 2)
            if info["widthPt"] is not None
            else None,
            "heightPt": round(info["heightPt"], 2)
            if info["heightPt"] is not None
            else None,
        },
        "rotation": info["rotation"],
        "encrypted": info["encrypted"],
    }
    if form_version:
        pdf_metadata["formVersion"] = form_version
    if corpus_entry is not None:
        pdf_metadata["corpus"] = {
            key: corpus_entry[key]
            for key in ("id", "family", "split", "templateLineage")
        }

    return {
        "schemaVersion": SCHEMA_VERSION,
        "kind": "fex-de-reference-extraction",
        "tool": "tools/corpus/fex-de/extract_reference.py",
        "pdf": pdf_metadata,
        "acroForm": acroform,
        "text": text,
        "vectors": trace,
        "contrast": {
            "backgrounds": backgrounds,
            "colors": _collect_colors(vector_colors, text_colors),
        },
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--form-version")
    args = parser.parse_args(argv)

    if not args.pdf.is_file():
        parser.error(f"PDF not found: {args.pdf}")
    try:
        extraction = extract(
            args.pdf,
            manifest=args.manifest,
            form_version=args.form_version,
        )
    except ToolUnavailable as error:
        print(f"UNAVAILABLE: {error}", file=sys.stderr)
        return 2
    except (ExtractionError, OSError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(extraction, indent=1, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    acroform = extraction["acroForm"]
    text = extraction["text"]
    vectors = extraction["vectors"]
    print(
        "extracted "
        f"{extraction['pdf']['sha256'][:12]} pages={extraction['pdf']['pageCount']} "
        f"fields={acroform['fieldCount']} filled={acroform['filledFieldCount']} "
        f"textLines={text['lineCount']} rects={vectors['rectCount']} "
        f"writingLines={vectors['writingLineCount']} "
        f"groups={vectors['groupCount']}",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
