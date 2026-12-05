"""Inventory of the document primitives available for a loaded document."""
from __future__ import annotations

from collections import Counter
from typing import Any

from .model import DocumentPrimitives


def inventory(document: DocumentPrimitives) -> dict[str, Any]:
    text_lines = sum(len(page.text_lines) for page in document.pages)
    tokens = sum(len(page.tokens) for page in document.pages)
    chars = sum(len(line.chars) for page in document.pages for line in page.text_lines)
    paths = [path for page in document.pages for path in page.vector_paths]
    widgets = [widget for page in document.pages for widget in page.widgets]
    font_names = Counter(
        line.font_name
        for page in document.pages
        for line in page.text_lines
        if line.font_name
    )
    font_sizes = Counter(
        round(line.font_size_pt, 2)
        for page in document.pages
        for line in page.text_lines
        if line.font_size_pt is not None
    )
    line_widths = Counter(
        round(path.line_width_pt, 2)
        for path in paths
        if path.line_width_pt is not None
    )
    widget_types = Counter(widget.field_type for widget in widgets)
    return {
        "pageCount": document.page_count,
        "sourceKind": "digital-pdf" if document.is_digital else "raster",
        "hasTaggedStructure": document.has_tagged_structure,
        "hasXfa": document.has_xfa,
        "hasAcroForm": document.has_acroform,
        "language": document.language,
        "textLayer": {
            "lines": text_lines,
            "wordTokens": tokens,
            "charQuads": chars,
            "fontNames": dict(font_names),
            "fontSizesPt": {str(key): count for key, count in sorted(font_sizes.items())},
            "baselinesAvailable": any(
                line.baseline_y is not None
                for page in document.pages
                for line in page.text_lines
            ),
        },
        "vector": {
            "paths": len(paths),
            "strokes": sum(1 for path in paths if path.kind == "stroke"),
            "fills": sum(1 for path in paths if path.kind == "fill"),
            "closedPaths": sum(1 for path in paths if path.closed),
            "lineWidthsPt": {str(key): count for key, count in sorted(line_widths.items())},
            "dashArrays": sum(1 for path in paths if path.dash is not None),
        },
        "widgets": {
            "count": len(widgets),
            "withTooltip": sum(1 for widget in widgets if widget.has_tooltip),
            "withParentLink": sum(1 for widget in widgets if widget.parent_name),
            "fieldTypes": dict(widget_types),
            "withRect": sum(1 for widget in widgets if widget.rect is not None),
        },
        "rasterEvidence": {
            "supported": True,
            "ocrWords": tokens if not document.is_digital else 0,
            "note": "a raster page carries OCR tokens only; PDF-only evidence is rejected by the model",
        },
        "notes": list(document.notes),
    }
