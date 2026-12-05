"""Readers for the PDF-side evidence in the shared primitive model.

Only primary document data is read: MuPDF structured text and trace output,
Poppler word boxes, qpdf AcroForm metadata and the PDF catalog. No product
prediction, ground truth or OCR result is fed into these loaders.

The readers are intentionally bounded. They do not try to re-implement PDFBox
or a full PDF parser; they extract exactly the primitives the lab needs and
leave unsupported PDF features as explicit ``notes`` instead of guessing.
"""
from __future__ import annotations

import json
import re
import subprocess
import xml.etree.ElementTree as ElementTree
from pathlib import Path
from typing import Any, Iterable, Sequence

from .model import (
    DocumentPrimitives,
    PagePrimitives,
    PrimitiveError,
    Rect,
    TextChar,
    TextLine,
    TextToken,
    VectorPath,
    Widget,
)

_XHTML = "{http://www.w3.org/1999/xhtml}"


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def _walk(element: ElementTree.Element, name: str) -> Iterable[ElementTree.Element]:
    for child in element.iter():
        if _local(child.tag) == name:
            yield child


def _rect_from_bbox(bbox: dict[str, Any]) -> Rect:
    return Rect(
        float(bbox.get("x", 0)),
        float(bbox.get("y", 0)),
        float(bbox.get("w", 0)),
        float(bbox.get("h", 0)),
    )


def _quad_rect(quad: str) -> Rect:
    values = [float(value) for value in quad.split()]
    if len(values) != 8:
        raise PrimitiveError(f"quad needs 8 values, got {len(values)}")
    xs = values[0::2]
    ys = values[1::2]
    x0, x1 = min(xs), max(xs)
    y0, y1 = min(ys), max(ys)
    return Rect(x0, y0, x1 - x0, y1 - y0)


def parse_stext_xml(xml_text: str, page_index: int) -> PagePrimitives:
    """Parse MuPDF ``-F stext`` XML with characters, lines, fonts and baselines."""
    root = ElementTree.fromstring(xml_text)
    pages = list(_walk(root, "page"))
    if not pages:
        raise PrimitiveError("stext XML has no page")
    page = pages[0]
    width = float(page.get("width", "0"))
    height = float(page.get("height", "0"))
    lines: list[TextLine] = []
    tokens: list[TextToken] = []
    order = 0
    for block in _walk(page, "block"):
        font = next(iter(_walk(block, "font")), None)
        font_name = font.get("name") if font is not None else None
        font_size = float(font.get("size", "0")) if font is not None else None
        for line in _walk(block, "line"):
            text = line.get("text", "")
            if not text.strip():
                continue
            chars: list[TextChar] = []
            for char in _walk(line, "char"):
                if char.get("quad") is None:
                    continue
                chars.append(
                    TextChar(
                        char=char.get("c", ""),
                        rect=_quad_rect(char.get("quad", "")),
                        baseline_x=float(char.get("x", "0")),
                        baseline_y=float(char.get("y", "0")),
                        font_name=font_name,
                        font_size_pt=font_size,
                        color=char.get("color"),
                    )
                )
            bbox = re.split(r"\s+", line.get("bbox", "").strip())
            if len(bbox) == 4:
                rect = Rect(
                    float(bbox[0]),
                    float(bbox[1]),
                    float(bbox[2]) - float(bbox[0]),
                    float(bbox[3]) - float(bbox[1]),
                )
            elif chars:
                rect = chars[0].rect
                for char in chars[1:]:
                    rect = rect.union(char.rect)
            else:
                continue
            lines.append(
                TextLine(
                    text=text,
                    rect=rect,
                    source="pdf-text-layer",
                    reading_order=order,
                    font_name=font_name,
                    font_size_pt=font_size,
                    baseline_x=chars[0].baseline_x if chars else None,
                    baseline_y=chars[0].baseline_y if chars else None,
                    chars=tuple(chars),
                )
            )
            order += 1
    return PagePrimitives(
        page_index=page_index,
        width_pt=width,
        height_pt=height,
        rotation=0,
        source_kind="digital-pdf",
        text_lines=tuple(lines),
        tokens=tuple(tokens),
        notes=("stext-page-index-from-single-page-render",),
    )


def parse_pdftotext_bbox(xml_text: str) -> tuple[PagePrimitives, ...]:
    """Parse Poppler ``pdftotext -bbox-layout`` into digital page primitives."""
    root = ElementTree.fromstring(xml_text)
    pages: list[PagePrimitives] = []
    for page_index, page in enumerate(_walk(root, "page")):
        width = float(page.get("width", "0"))
        height = float(page.get("height", "0"))
        lines: list[TextLine] = []
        tokens: list[TextToken] = []
        order = 0
        for line_element in _walk(page, "line"):
            words = [word for word in _walk(line_element, "word") if (word.text or "").strip()]
            if not words:
                continue
            rects = [
                Rect(
                    float(word.get("xMin", "0")),
                    float(word.get("yMin", "0")),
                    float(word.get("xMax", "0")) - float(word.get("xMin", "0")),
                    float(word.get("yMax", "0")) - float(word.get("yMin", "0")),
                )
                for word in words
            ]
            rect = rects[0]
            for other in rects[1:]:
                rect = rect.union(other)
            text = " ".join((word.text or "").strip() for word in words)
            lines.append(
                TextLine(
                    text=text,
                    rect=rect,
                    source="pdf-text-layer",
                    reading_order=order,
                )
            )
            for word, word_rect in zip(words, rects):
                tokens.append(
                    TextToken(
                        text=(word.text or "").strip(),
                        rect=word_rect,
                        source="pdf-text-layer",
                        line_index=order,
                        order=len(tokens),
                    )
                )
            order += 1
        pages.append(
            PagePrimitives(
                page_index=page_index,
                width_pt=width,
                height_pt=height,
                rotation=0,
                source_kind="digital-pdf",
                text_lines=tuple(lines),
                tokens=tuple(tokens),
            )
        )
    if not pages:
        raise PrimitiveError("pdftotext bbox XML has no page")
    return tuple(pages)


def _matrix(transform: str | None) -> tuple[float, float, float, float, float, float]:
    if not transform:
        return (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
    values = [float(value) for value in transform.split()]
    if len(values) != 6:
        return (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
    return tuple(values)  # type: ignore[return-value]


def _apply(matrix: tuple[float, float, float, float, float, float], x: float, y: float) -> tuple[float, float]:
    a, b, c, d, e, f = matrix
    return (a * x + c * y + e, b * x + d * y + f)


def parse_trace_xml(xml_text: str, page_index: int) -> tuple[VectorPath, ...]:
    """Parse MuPDF ``-F trace`` paths in page-display points."""
    root = ElementTree.fromstring(xml_text)
    pages = list(_walk(root, "page"))
    if not pages:
        raise PrimitiveError("trace XML has no page")
    page = pages[0]
    paths: list[VectorPath] = []
    order = 0
    for element in _walk(page, "stroke_path"):
        kind = "stroke"
        paths.append(_path_from_element(element, kind, order))
        order += 1
    for element in _walk(page, "fill_path"):
        paths.append(_path_from_element(element, "fill", order))
        order += 1
    return tuple(path for path in paths if path.rect.width > 0 or path.rect.height > 0)


def _path_from_element(element: ElementTree.Element, kind: str, order: int) -> VectorPath:
    matrix = _matrix(element.get("transform"))
    points: list[tuple[float, float]] = []
    closed = False
    for child in element:
        tag = _local(child.tag)
        if tag in ("moveto", "lineto"):
            points.append(_apply(matrix, float(child.get("x", "0")), float(child.get("y", "0"))))
        elif tag == "curveto":
            for suffix in ("", "2", "3"):
                points.append(
                    _apply(
                        matrix,
                        float(child.get("x" + suffix, "0")),
                        float(child.get("y" + suffix, "0")),
                    )
                )
        elif tag == "closepath":
            closed = True
    if not points:
        return VectorPath(kind=kind, rect=Rect(0, 0, 0, 0), point_count=0, order=order)
    xs = [point[0] for point in points]
    ys = [point[1] for point in points]
    x0, x1 = min(xs), max(xs)
    y0, y1 = min(ys), max(ys)
    line_width = element.get("linewidth")
    return VectorPath(
        kind=kind,  # type: ignore[arg-type]
        rect=Rect(x0, y0, x1 - x0, y1 - y0),
        point_count=len(points),
        closed=closed,
        line_width_pt=float(line_width) if line_width is not None else None,
        color=element.get("color"),
        order=order,
    )


def parse_acroform_json(payload: str | bytes) -> tuple[Widget, ...]:
    """Parse qpdf ``--json --json-key=acroform`` field metadata.

    ``/TU`` (tooltip) is exposed by qpdf as ``alternativename``; the fully
    qualified field name is ``fullname`` and the parent link is ``parent``.
    Rectangles are not part of this qpdf view and stay ``None`` here; the lab
    takes widget geometry from the GT-independent trace or from a caller that
    reads the widget object.
    """
    data = json.loads(payload)
    form = data.get("acroform") or {}
    widgets: list[Widget] = []
    for field in form.get("fields", []):
        field_type = field.get("fieldtype")
        page_pos = field.get("pageposfrom1")
        page_index = int(page_pos) - 1 if page_pos else 0
        widgets.append(
            Widget(
                page_index=page_index,
                field_name=field.get("fullname") or field.get("partialname") or "",
                rect=None,
                field_type=field_type,
                tooltip=field.get("alternativename") or field.get("mappingname"),
                parent_name=field.get("parent"),
                field_flags=field.get("fieldflags"),
                annotation_flags=(field.get("annotation") or {}).get("annotationflags"),
            )
        )
    return tuple(widgets)


def parse_pdfinfo(text: str) -> dict[str, Any]:
    info: dict[str, Any] = {}
    for line in text.splitlines():
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        info[key.strip().lower()] = value.strip()
    return info


def catalog_flags(catalog_text: str) -> dict[str, Any]:
    """Read tag/XFA/language facts from a PDF catalog dictionary dump."""
    return {
        "has_tagged_structure": "/StructTreeRoot" in catalog_text
        and "/Marked true" in catalog_text,
        "has_xfa": "/XFA" in catalog_text,
        "has_acroform": "/AcroForm" in catalog_text,
        "language": _catalog_language(catalog_text),
    }


def _catalog_language(catalog_text: str) -> str | None:
    match = re.search(r"/Lang\s*\(([^)]*)\)", catalog_text)
    return match.group(1) if match else None


def load_document(
    pdf: Path,
    *,
    document_id: str,
    source_sha256: str | None = None,
    run: Any = subprocess.run,
) -> DocumentPrimitives:
    """Load a digital PDF into the shared primitive model using host tools."""
    pdf = Path(pdf)
    page_count = _pdf_page_count(pdf, run)
    text_pages = parse_pdftotext_bbox(_run_text(["pdftotext", "-bbox-layout", "-enc", "UTF-8", str(pdf), "-"], run))
    if len(text_pages) != page_count:
        raise PrimitiveError("pdftotext page count does not match pdfinfo")
    trace_text = _run_text(["mutool", "draw", "-F", "trace", "-o", "-", str(pdf)], run)
    stext_text = _run_text(["mutool", "draw", "-F", "stext", "-o", "-", str(pdf)], run)
    # MuPDF emits all pages in one document; split by page element.
    stext_pages = _split_stext(stext_text)
    trace_pages = _split_trace(trace_text)
    if len(stext_pages) != page_count or len(trace_pages) != page_count:
        raise PrimitiveError("MuPDF page count does not match pdfinfo")
    acroform = parse_acroform_json(_run_text(["qpdf", "--json", "--json-key=acroform", str(pdf)], run))
    by_page: dict[int, list[Widget]] = {}
    for widget in acroform:
        by_page.setdefault(widget.page_index, []).append(widget)
    pages: list[PagePrimitives] = []
    for index, text_page in enumerate(text_pages):
        stext_page = parse_stext_xml(stext_pages[index], index)
        paths = parse_trace_xml(trace_pages[index], index)
        pages.append(
            PagePrimitives(
                page_index=index,
                width_pt=text_page.width_pt,
                height_pt=text_page.height_pt,
                rotation=0,
                source_kind="digital-pdf",
                text_lines=stext_page.text_lines or text_page.text_lines,
                tokens=text_page.tokens,
                vector_paths=paths,
                widgets=tuple(by_page.get(index, [])),
            )
        )
    trailer = _run_text(["mutool", "show", str(pdf), "trailer"], run)
    root_match = re.search(r"/Root\s+(\d+)\s+0\s+R", trailer)
    catalog_text = (
        _run_text(["mutool", "show", str(pdf), root_match.group(1)], run)
        if root_match
        else ""
    )
    catalog = catalog_flags(catalog_text)
    return DocumentPrimitives(
        document_id=document_id,
        source_sha256=source_sha256,
        page_count=page_count,
        pages=tuple(pages),
        has_tagged_structure=bool(catalog["has_tagged_structure"]),
        has_xfa=bool(catalog["has_xfa"]),
        has_acroform=bool(catalog["has_acroform"]),
        language=catalog.get("language"),
        notes=("rectangles-of-acroform-widgets-not-loaded-by-qpdf-acroform-view",),
    )


def _pdf_page_count(pdf: Path, run: Any) -> int:
    info = parse_pdfinfo(_run_text(["pdfinfo", str(pdf)], run))
    return int(info.get("pages", "0"))


def _run_text(command: list[str], run: Any) -> str:
    completed = run(command, capture_output=True, text=True)
    if completed.returncode != 0:
        raise PrimitiveError(f"{command[0]} failed: {completed.stderr[:200]}")
    return completed.stdout


def _split_stext(xml_text: str) -> list[str]:
    root = ElementTree.fromstring(xml_text)
    pages = [page for page in root if _local(page.tag) == "page"]
    return [ElementTree.tostring(page, encoding="unicode") for page in pages]


def _split_trace(xml_text: str) -> list[str]:
    root = ElementTree.fromstring(xml_text)
    pages = [page for page in root if _local(page.tag) == "page"]
    return [ElementTree.tostring(page, encoding="unicode") for page in pages]


def _strip_u(value: Any) -> Any:
    if isinstance(value, str) and value.startswith("u:"):
        return value[2:]
    return value


def _ref_number(value: Any) -> int | None:
    if isinstance(value, str):
        match = re.match(r"(\d+)\s+0\s+R", value)
        if match:
            return int(match.group(1))
    return None


def _qpdf_parts(data: Any) -> tuple[dict[str, Any], dict[str, Any]]:
    """Return (page metadata, object table) for the supported qpdf JSON shapes."""
    if isinstance(data, list):
        pages = data[0] if isinstance(data[0], dict) else {}
        return pages, data[1]
    if isinstance(data, dict) and isinstance(data.get("qpdf"), list):
        return data, data["qpdf"][1]
    return data if isinstance(data, dict) else {}, data.get("objects", {}) if isinstance(data, dict) else {}


def parse_qpdf_widgets(qpdf_json_text: str) -> tuple[Widget, ...]:
    """Read widget geometry, hierarchy and tooltips from a full qpdf JSON dump.

    Unlike ``qpdf --json-key=acroform`` this view keeps ``/Rect`` and ``/P``.
    Rectangles are converted from PDF user space (bottom-left origin) to the
    top-left page-display space used by :class:`~info_loss.model.Rect`.
    """
    data = json.loads(qpdf_json_text)
    pages_json, objects = _qpdf_parts(data)
    pages: dict[int, tuple[int, float]] = {}
    for page_index, page in enumerate(pages_json.get("pages", [])):
        obj = _ref_number(page.get("object"))
        if obj is not None:
            value = objects.get(f"obj:{obj} 0 R", {}).get("value", {})
            box = value.get("/CropBox") or value.get("/MediaBox") or [0, 0, 595.32, 841.92]
            pages[obj] = (page_index, float(box[3]) - float(box[1]))

    def name_chain(value: dict[str, Any], objects: dict[str, Any]) -> tuple[str | None, str | None, str | None, list[str]]:
        parts: list[str] = []
        tooltip = None
        field_type = None
        parents: list[str] = []
        current = value
        seen: set[str] = set()
        while isinstance(current, dict):
            partial = _strip_u(current.get("/T"))
            if partial:
                parts.append(str(partial))
            tooltip = tooltip or _strip_u(current.get("/TU"))
            field_type = field_type or current.get("/FT")
            parent_ref = current.get("/Parent")
            parent_number = _ref_number(parent_ref)
            if parent_number is None or parent_ref in seen:
                break
            seen.add(parent_ref)
            parents.append(str(parent_ref))
            current = objects.get(f"obj:{parent_number} 0 R", {}).get("value", {})
        return ".".join(reversed(parts)) or None, tooltip, field_type, parents

    widgets: list[Widget] = []
    for key, entry in objects.items():
        value = entry.get("value") if isinstance(entry, dict) else None
        if not isinstance(value, dict) or value.get("/Subtype") != "/Widget":
            continue
        page_number = _ref_number(value.get("/P"))
        if page_number not in pages or "/Rect" not in value:
            continue
        page_index, page_height = pages[page_number]
        x0, y0, x1, y1 = (float(v) for v in value["/Rect"][:4])
        x0, x1 = sorted((x0, x1))
        y0, y1 = sorted((y0, y1))
        name, tooltip, field_type, parents = name_chain(value, objects)
        widgets.append(
            Widget(
                page_index=page_index,
                field_name=name or "",
                rect=Rect(x0, page_height - y1, x1 - x0, y1 - y0),
                field_type=field_type,
                tooltip=tooltip,
                parent_name=parents[0] if parents else None,
                field_flags=value.get("/Ff"),
                annotation_flags=value.get("/F"),
                source="qpdf-object",
            )
        )
    return tuple(sorted(widgets, key=lambda widget: (widget.page_index, widget.rect.y if widget.rect else 0, widget.rect.x if widget.rect else 0)))


def attach_widgets(document: DocumentPrimitives, widgets: Sequence[Widget]) -> DocumentPrimitives:
    """Return a document whose pages carry the given AcroForm widgets."""
    by_page: dict[int, list[Widget]] = {}
    for widget in widgets:
        by_page.setdefault(widget.page_index, []).append(widget)
    pages = tuple(
        PagePrimitives(
            page_index=page.page_index,
            width_pt=page.width_pt,
            height_pt=page.height_pt,
            rotation=page.rotation,
            source_kind=page.source_kind,
            text_lines=page.text_lines,
            tokens=page.tokens,
            vector_paths=page.vector_paths,
            widgets=tuple(by_page.get(page.page_index, [])),
            raster_width_px=page.raster_width_px,
            raster_height_px=page.raster_height_px,
            dpi=page.dpi,
            notes=page.notes,
        )
        for page in document.pages
    )
    return DocumentPrimitives(
        document_id=document.document_id,
        source_sha256=document.source_sha256,
        page_count=document.page_count,
        pages=pages,
        has_tagged_structure=document.has_tagged_structure,
        has_xfa=document.has_xfa,
        has_acroform=document.has_acroform,
        language=document.language,
        notes=document.notes,
    )


_FONT_TYPES = ("/Type0", "/Type1", "/TrueType", "/Type3", "/MMType1", "/CIDFontType0", "/CIDFontType2")


def parse_qpdf_fonts(qpdf_json_text: str) -> dict[str, Any]:
    """List font dictionaries and whether widths/descriptors/embeddings exist."""
    data = json.loads(qpdf_json_text)
    _, objects = _qpdf_parts(data)
    fonts: list[dict[str, Any]] = []
    for key, entry in objects.items():
        value = entry.get("value") if isinstance(entry, dict) else None
        if not isinstance(value, dict) or value.get("/Type") != "/Font":
            continue
        descriptor = value.get("/FontDescriptor")
        descriptor_value = {}
        number = _ref_number(descriptor)
        if number is not None:
            descriptor_value = objects.get(f"obj:{number} 0 R", {}).get("value", {})
        fonts.append(
            {
                "object": key,
                "baseFont": _strip_u(value.get("/BaseFont")),
                "subtype": value.get("/Subtype"),
                "hasWidths": "/Widths" in value or "/W" in value,
                "hasFontDescriptor": descriptor is not None,
                "embedded": any(name in descriptor_value for name in ("/FontFile", "/FontFile2", "/FontFile3")),
                "encoding": value.get("/Encoding"),
            }
        )
    return {
        "count": len(fonts),
        "fonts": fonts,
        "withWidths": sum(1 for font in fonts if font["hasWidths"]),
        "withDescriptor": sum(1 for font in fonts if font["hasFontDescriptor"]),
        "embedded": sum(1 for font in fonts if font["embedded"]),
    }


_STRUCT_TAGS = {
    "/Document", "/Part", "/Sect", "/Div", "/Table", "/TR", "/TH", "/TD",
    "/Form", "/Figure", "/P", "/Span", "/L", "/LI", "/Lbl",
}


def parse_structure(qpdf_json_text: str, content_stream_text: str = "") -> dict[str, Any]:
    """Count tagged-structure elements and marked-content references."""
    data = json.loads(qpdf_json_text)
    _, objects = _qpdf_parts(data)
    tags: dict[str, int] = {}
    for entry in objects.values():
        value = entry.get("value") if isinstance(entry, dict) else None
        if not isinstance(value, dict):
            continue
        tag = value.get("/S")
        if tag in _STRUCT_TAGS and "/P" in value:
            tags[tag] = tags.get(tag, 0) + 1
    return {
        "tags": dict(sorted(tags.items())),
        "elementCount": sum(tags.values()),
        "mcidMarkers": len(re.findall(r"/MCID\s+\d+", content_stream_text)),
        "artifactMarkers": len(re.findall(r"/Artifact\b", content_stream_text)),
    }


def parse_content_operations(
    pdf: Path,
    qpdf_json_text: str,
    *,
    run: Any = subprocess.run,
) -> dict[str, Any]:
    """Count graphics/text operators per page from the decoded content streams."""
    data = json.loads(qpdf_json_text)
    pages_json, objects = _qpdf_parts(data)
    pages_meta = pages_json.get("pages", [])
    per_page: list[dict[str, Any]] = []
    for page_index, page in enumerate(pages_meta):
        refs = [str(item).split()[0] for item in page.get("contents", [])]
        completed = run(["mutool", "show", str(pdf), *refs], capture_output=True, text=True)
        if completed.returncode != 0:
            raise PrimitiveError(f"mutool show failed: {completed.stderr[:200]}")
        streams = re.findall(r"stream\r?\n(.*?)endstream", completed.stdout, re.S)
        body = "\n".join(streams)
        widths = [float(value) for value in re.findall(r"(?m)^\s*([-\d.]+)\s+w\s*$", body)]
        dashes = re.findall(r"(?m)^\s*\[([^\]]*)\]\s*([-\d.]+)\s+d\s*$", body)
        per_page.append(
            {
                "pageIndex": page_index,
                "contentStreams": len(streams),
                "lineWidthsPt": sorted(set(widths)),
                "dashOperators": len(dashes),
                "dashArrays": [f"[{item[0].strip()}] {item[1]} d" for item in dashes],
                "rectangles": len(re.findall(r"(?m)^\s*[-\d.]+\s+[-\d.]+\s+[-\d.]+\s+[-\d.]+\s+re\s*$", body)),
                "strokeOps": len(re.findall(r"(?m)\b(?:S|s)\s*$", body)),
                "fillOps": len(re.findall(r"(?m)\b(?:f\*?|B\*?|b\*?)\s*$", body)),
                "clipOps": len(re.findall(r"(?m)\b(?:W|W\*)\s*$", body)),
                "textObjects": body.count("BT"),
                "renderModes": {
                    mode: len(re.findall(rf"(?m)^\s*{mode}\s+Tr\b", body))
                    for mode in sorted(set(re.findall(r"(?m)^\s*(\d+)\s+Tr\b", body)))
                },
                "fontSelections": len(re.findall(r"(?m)/[A-Za-z0-9]+\s+[-\d.]+\s+Tf\b", body)),
                "mcidMarkers": len(re.findall(r"/MCID\s+\d+", body)),
                "artifactMarkers": len(re.findall(r"/Artifact\b", body)),
            }
        )
    return {
        "pages": per_page,
        "lineWidthsPt": sorted({width for page in per_page for width in page["lineWidthsPt"]}),
        "dashOperators": sum(page["dashOperators"] for page in per_page),
        "rectangles": sum(page["rectangles"] for page in per_page),
        "strokeOps": sum(page["strokeOps"] for page in per_page),
        "fillOps": sum(page["fillOps"] for page in per_page),
        "textObjects": sum(page["textObjects"] for page in per_page),
    }


def parse_pdf_evidence(
    pdf: Path,
    *,
    qpdf_json_text: str | None = None,
    run: Any = subprocess.run,
) -> dict[str, Any]:
    """Collect the PDF-side primitive inventory used by the report."""
    pdf = Path(pdf)
    qpdf_text = qpdf_json_text or _run_text(["qpdf", "--json", str(pdf)], run)
    data = json.loads(qpdf_text)
    pages_json, objects = _qpdf_parts(data)
    catalog = {}
    trailer = objects.get("trailer", {}).get("value", {})
    root_number = _ref_number(trailer.get("/Root"))
    if root_number is not None:
        catalog = objects.get(f"obj:{root_number} 0 R", {}).get("value", {})
    widgets = parse_qpdf_widgets(qpdf_text)
    content = parse_content_operations(pdf, qpdf_text, run=run)
    structure = parse_structure(qpdf_text)
    structure["mcidMarkers"] = sum(page["mcidMarkers"] for page in content["pages"])
    structure["artifactMarkers"] = sum(page["artifactMarkers"] for page in content["pages"])
    fonts = parse_qpdf_fonts(qpdf_text)
    page_objects = [
        {"object": page.get("object"), "contents": page.get("contents", [])}
        for page in pages_json.get("pages", [])
    ]
    return {
        "catalog": {
            "hasStructTreeRoot": "/StructTreeRoot" in catalog,
            "hasAcroForm": "/AcroForm" in catalog,
            "hasXfa": "/XFA" in catalog,
            "language": _strip_u(catalog.get("/Lang")),
            "marked": bool((catalog.get("/MarkInfo") or {}).get("/Marked")),
        },
        "objectOrder": {
            "objectCount": len(objects) - (1 if "trailer" in objects else 0),
            "firstObjectKeys": list(objects)[:5],
            "lastObjectKeys": list(objects)[-5:],
            "pageObjects": page_objects,
        },
        "widgets": {
            "count": len(widgets),
            "withRect": sum(1 for widget in widgets if widget.rect is not None),
            "withTooltip": sum(1 for widget in widgets if widget.tooltip),
            "withParentLink": sum(1 for widget in widgets if widget.parent_name),
            "fieldTypes": dict(
                sorted(
                    (str(kind), sum(1 for widget in widgets if widget.field_type == kind))
                    for kind in {widget.field_type for widget in widgets}
                )
            ),
        },
        "structure": structure,
        "fonts": fonts,
        "content": content,
        "missing": [
            "MuPDF trace exposes stroke width and colour but no dash array; dashes are read separately from the content stream.",
            "Font glyph advance widths are present in the font dictionaries but are not resolved to per-character advances.",
            "Text render mode 3 (invisible) occurs in the content stream; the text layer may contain non-painted characters.",
            "Pixel alpha, blend modes and tile patterns are not part of the primitive model.",
        ],
    }
