#!/usr/bin/env python3
"""Extract independent field-and-label ground truth from an official form PDF.

The ground truth is built only from primary document evidence:

* native AcroForm widget rectangles (``qpdf --json --json-key=acroform`` plus
  ``qpdf --show-object`` for ``/Rect``, ``/F``, ``/Ff``, ``/A`` and ``/AA``);
* MuPDF structured text char quads (``mutool draw -F stext``) for the printed
  label text and its rectangles;
* the reference trace of ``tools/corpus/fex-de/extract_reference.py`` for
  printed vector rectangles and writing lines.

No product recognition output, no network and no cloud service is used. The
extractor is deterministic on one host: identical PDF + manifest + tool
versions produce byte-identical JSON (sorted keys, fixed rounding, no
timestamps). ``source.determinismScope`` records that this byte guarantee is
verified only for the named host and tool versions.

Every emitted document is bound to the exact source PDF by sha256
(``source.sourceBinding``). ``require_source_binding`` refuses to apply a
ground truth to a different PDF edition unless that edition is listed as a
documented correspondence in the binding.

Coordinate space: page-display points (PDF points, top-left origin, y down),
after page rotation and crop-box offset, matching the recognition pipeline and
``tools/corpus/manifest.schema.json``. The rotation transform is documented in
``ROTATION_TRANSFORM`` and exercised by the tests.

Usage:
    python3 tools/corpus/fex-de/extract_ground_truth.py \
        --pdf /host/corpus/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf \
        --manifest tools/corpus/fex-de/manifest.json \
        --out specs/.../2026-12-04-fex-de-gt/validation/wohngeld-bayern-mietzuschuss.json \
        [--sealed] [--artifact-root specs/.../2026-12-04-fex-de-gt]

Exit codes: 0 success, 1 extraction/validation failure, 2 usage/tool missing.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree
from pathlib import Path
from typing import Any, Iterable

SCHEMA_VERSION = "1.1.0"
EXTRACTOR_VERSION = "1.2.0"
ARTIFACT_MANIFEST_VERSION = "1.2.0"
KIND = "fex-de-field-ground-truth"
REQUIRED_TOOLS = ("qpdf", "mutool", "pdfinfo")
PAGE_BOUND_TOLERANCE = 0.01
LABEL_VERIFICATION = ("none", "text-confirmed", "ambiguous")
ROTATION_TRANSFORM = (
    "crop-relative user space (u,v), crop width W, crop height H; display "
    "(x,y), top-left: rot0=(u, H-v); rot90=(v, u) with display WxH -> HxW; "
    "rot180=(W-u, v); rot270=(H-v, W-u) with display WxH -> HxW"
)
MIN_LABEL_LETTERS = 2
MAX_LABEL_CANDIDATES = 3
LABEL_MIN_SCORE = 0.25
AMBIGUOUS_RATIO = 0.80
VECTOR_IOU_MIN = 0.5
VECTOR_CONTAINMENT_MIN = 0.8
CALCULATION_RE = re.compile(rb"/AA\s*<<(.*?)>>", re.DOTALL)
RECT_RE = re.compile(
    rb"/Rect\s*\[\s*([-+0-9.]+)\s+([-+0-9.]+)\s+([-+0-9.]+)\s+([-+0-9.]+)\s*\]"
)
NUMBER_RE = re.compile(rb"([-+0-9.]+)")
REF_RE = re.compile(r"^\s*(\d+)\s+0\s+R\s*$")

TYPE_BY_FIELD_TYPE = {
    "/Tx": "text",
    "/Btn": "checkbox",
    "/Ch": "choice",
    "/Sig": "signature",
}
TYPE_ABBREVIATION = {
    "text": "text",
    "multiline": "text",
    "number": "num",
    "date": "date",
    "checkbox": "check",
    "radio": "radio",
    "choice": "choice",
    "signature": "sig",
}


class ExtractionError(Exception):
    """The PDF could not be measured into a consistent ground truth."""


class ToolUnavailable(Exception):
    """A required host tool is missing."""


class SourceBindingError(ExtractionError):
    """The ground truth is bound to a different source PDF edition."""


def require_source_binding(document: dict[str, Any], source_sha256: str) -> None:
    """Refuse to apply a GT document to an unbound PDF edition.

    A GT is valid only for the exact source sha256 it was measured from.
    Another edition is accepted only when the document records a documented
    correspondence entry for that sha256 (for example a byte-level re-issue of
    the same template). No implicit path, filename, template-lineage or
    family match is accepted.
    """
    binding = document.get("source", {}).get("sourceBinding", {})
    bound = binding.get("sourcePdfSha256")
    if source_sha256 == bound:
        return
    for correspondence in binding.get("correspondence", []):
        if correspondence.get("sha256") == source_sha256:
            return
    raise SourceBindingError(
        f"ground truth {document.get('form', {}).get('id')} is bound to "
        f"{bound} and has no documented correspondence for {source_sha256}"
    )


def _within_page(
    rect: tuple[float, float, float, float], geometry: dict[str, Any]
) -> bool:
    """True when a display rect lies inside the display page box."""
    return (
        rect[0] >= -PAGE_BOUND_TOLERANCE
        and rect[1] >= -PAGE_BOUND_TOLERANCE
        and rect[2] <= geometry["widthPt"] + PAGE_BOUND_TOLERANCE
        and rect[3] <= geometry["heightPt"] + PAGE_BOUND_TOLERANCE
    )


def _run(command: list[str], *, accept: tuple[int, ...] = (0,)) -> bytes:
    completed = subprocess.run(command, capture_output=True)
    if completed.returncode not in accept:
        detail = completed.stderr.decode("utf-8", "replace").strip()
        raise ExtractionError(
            f"{' '.join(command[:2])} failed ({completed.returncode}): {detail[:300]}"
        )
    return completed.stdout


def tool_versions() -> list[dict[str, str]]:
    for tool in REQUIRED_TOOLS:
        if not shutil.which(tool):
            raise ToolUnavailable(f"{tool} is required for ground-truth extraction")
    versions = []
    for tool, command in (
        ("qpdf", ["qpdf", "--version"]),
        ("mutool", ["mutool", "-v"]),
        ("pdfinfo", ["pdfinfo", "-v"]),
    ):
        output = subprocess.run(command, capture_output=True, text=True)
        line = (output.stdout or output.stderr).strip().splitlines()
        text = line[0].strip() if line else ""
        if tool == "pdfinfo":
            match = re.search(r"version\s+([0-9.]+)", text)
            text = match.group(1) if match else text
        versions.append({"name": tool, "version": text})
    return versions


def _round(value: float) -> float:
    rounded = round(float(value), 2)
    return 0.0 if rounded == 0.0 else rounded


def _rect_dict(x0: float, y0: float, x1: float, y1: float) -> dict[str, float]:
    x0, x1 = sorted((float(x0), float(x1)))
    y0, y1 = sorted((float(y0), float(y1)))
    return {
        "xPt": _round(x0),
        "yPt": _round(y0),
        "widthPt": _round(x1 - x0),
        "heightPt": _round(y1 - y0),
    }


def _rect_tuple(rect: dict[str, float]) -> tuple[float, float, float, float]:
    x0 = rect["xPt"]
    y0 = rect["yPt"]
    return (x0, y0, x0 + rect["widthPt"], y0 + rect["heightPt"])


def _normalise(values: Iterable[float]) -> tuple[float, float, float, float]:
    x0, y0, x1, y1 = (float(v) for v in values)
    return (min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1))


def display_rect(
    rect: Iterable[float],
    *,
    rotation: int,
    crop_box: tuple[float, float, float, float],
) -> tuple[float, float, float, float]:
    """Map a PDF user-space rectangle to display points (top-left, y down)."""
    u0, v0, u1, v1 = _normalise(rect)
    cx0, cy0, cx1, cy1 = crop_box
    width = cx1 - cx0
    height = cy1 - cy0
    u0 -= cx0
    u1 -= cx0
    v0 -= cy0
    v1 -= cy0
    if rotation == 0:
        return (u0, height - v1, u1, height - v0)
    if rotation == 90:
        return (v0, u0, v1, u1)
    if rotation == 180:
        return (width - u1, v0, width - u0, v1)
    if rotation == 270:
        return (height - v1, width - u1, height - v0, width - u0)
    raise ExtractionError(f"unsupported rotation {rotation}")


def _overlap(a0: float, a1: float, b0: float, b1: float) -> float:
    return max(0.0, min(a1, b1) - max(a0, b0))


def _iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix = _overlap(a[0], a[2], b[0], b[2])
    iy = _overlap(a[1], a[3], b[1], b[3])
    if ix <= 0 or iy <= 0:
        return 0.0
    inter = ix * iy
    area_a = (a[2] - a[0]) * (a[3] - a[1])
    area_b = (b[2] - b[0]) * (b[3] - b[1])
    union = area_a + area_b - inter
    return inter / union if union > 0 else 0.0


def _containment(
    a: tuple[float, float, float, float], b: tuple[float, float, float, float]
) -> float:
    ix = _overlap(a[0], a[2], b[0], b[2])
    iy = _overlap(a[1], a[3], b[1], b[3])
    if ix <= 0 or iy <= 0:
        return 0.0
    inter = ix * iy
    area_a = (a[2] - a[0]) * (a[3] - a[1])
    area_b = (b[2] - b[0]) * (b[3] - b[1])
    smaller = min(area_a, area_b)
    return inter / smaller if smaller > 0 else 0.0


def _center_distance(
    a: tuple[float, float, float, float], b: tuple[float, float, float, float]
) -> float:
    dx = (a[0] + a[2]) / 2 - (b[0] + b[2]) / 2
    dy = (a[1] + a[3]) / 2 - (b[1] + b[3]) / 2
    return (dx * dx + dy * dy) ** 0.5


# --------------------------------------------------------------------------
# AcroForm
# --------------------------------------------------------------------------

def _qpdf_json(pdf: Path, key: str) -> dict[str, Any]:
    output = _run(
        ["qpdf", "--password=", "--json", f"--json-key={key}", str(pdf)],
        accept=(0, 3),
    )
    try:
        return json.loads(output)
    except json.JSONDecodeError as error:
        raise ExtractionError(f"qpdf {key} JSON is malformed: {error}") from error


def _qpdf_object(pdf: Path, reference: str) -> bytes:
    match = REF_RE.match(reference)
    number = match.group(1) if match else reference.split()[0]
    return _run(["qpdf", "--password=", f"--show-object={number}", str(pdf)])


def _parse_rect(raw: bytes) -> tuple[float, float, float, float] | None:
    match = RECT_RE.search(raw)
    if not match:
        return None
    return tuple(float(value) for value in match.groups())  # type: ignore[return-value]


def _parse_int(raw: bytes, key: bytes) -> int | None:
    match = re.search(rb"/" + key + rb"\s+(\d+)", raw)
    return int(match.group(1)) if match else None


def _parse_number_list(raw: bytes, key: bytes) -> tuple[float, float, float, float] | None:
    match = re.search(rb"/" + key + rb"\s*\[\s*([^\]]+)\]", raw)
    if not match:
        return None
    values = [float(v) for v in NUMBER_RE.findall(match.group(1))]
    if len(values) < 4:
        return None
    return (values[0], values[1], values[2], values[3])


def _parse_parent(raw: bytes) -> str | None:
    match = re.search(rb"/Parent\s+(\d+\s+0\s+R)", raw)
    return match.group(1).decode("ascii") if match else None


def _action_kind(raw: bytes) -> str | None:
    if b"/ResetForm" in raw:
        return "reset"
    if b"/SubmitForm" in raw:
        return "submit"
    return None


def _has_calculation(raw: bytes) -> bool:
    for block in CALCULATION_RE.findall(raw):
        if re.search(rb"/C\s", block):
            return True
    return False


def page_geometry(pdf: Path, page_reference: str) -> dict[str, Any]:
    """Return crop box, media box and clockwise rotation, walking parents."""
    raw = _qpdf_object(pdf, page_reference)
    reference: str | None = page_reference
    media_box = crop_box = None
    rotation = None
    for _ in range(8):
        if reference is None:
            break
        body = raw if reference == page_reference else _qpdf_object(pdf, reference)
        if media_box is None:
            media_box = _parse_number_list(body, b"MediaBox")
        if crop_box is None:
            crop_box = _parse_number_list(body, b"CropBox")
        if rotation is None:
            rotation = _parse_int(body, b"Rotate")
        reference = _parse_parent(body)
    if media_box is None:
        raise ExtractionError(f"page {page_reference} has no MediaBox")
    rotation = (rotation or 0) % 360
    if rotation not in (0, 90, 180, 270):
        raise ExtractionError(f"unsupported page rotation {rotation}")
    if crop_box is None:
        crop_box = media_box
    crop_width = crop_box[2] - crop_box[0]
    crop_height = crop_box[3] - crop_box[1]
    display_width, display_height = (
        (crop_height, crop_width) if rotation in (90, 270) else (crop_width, crop_height)
    )
    return {
        "mediaBox": [_round(v) for v in media_box],
        "cropBox": [_round(v) for v in crop_box],
        "rotation": rotation,
        "widthPt": _round(display_width),
        "heightPt": _round(display_height),
    }


def acroform_fields(pdf: Path) -> list[dict[str, Any]]:
    payload = _qpdf_json(pdf, "acroform")
    fields = payload.get("acroform", {}).get("fields", [])
    if not isinstance(fields, list):
        raise ExtractionError("qpdf acroform fields are not a list")
    return fields


def classify_field(field: dict[str, Any], *, action: str | None) -> tuple[str | None, str | None]:
    """Return (ground-truth type, widget kind) for one terminal AcroForm field."""
    field_type = str(field.get("fieldtype", ""))
    flags = int(field.get("fieldflags") or 0)
    if field.get("isradiobutton"):
        return "radio", "radio"
    if field.get("ischeckbox"):
        return "checkbox", "checkbox"
    if field.get("ischoice"):
        return "choice", "choice"
    if field.get("istext"):
        text_flags = flags
        if text_flags & (1 << 24):  # multi-line (bit 25, 1-based)
            return "multiline", "text"
        return "text", "text"
    if field_type == "/Sig":
        return "signature", "signature"
    if field_type == "/Btn":
        return None, "pushbutton"
    return TYPE_BY_FIELD_TYPE.get(field_type), "unknown"


# --------------------------------------------------------------------------
# Text runs and labels
# --------------------------------------------------------------------------

_CHAR_REF_RE = re.compile(rb"&#(x?[0-9A-Fa-f]+);")
_INVALID_XML_BYTES_RE = re.compile(rb"[\x00-\x08\x0b\x0c\x0e-\x1f]")


def _valid_xml_codepoint(value: int) -> bool:
    return (
        value in (0x09, 0x0A, 0x0D)
        or 0x20 <= value <= 0xD7FF
        or 0xE000 <= value <= 0xFFFD
        or 0x10000 <= value <= 0x10FFFF
    )


def sanitize_stext_xml(raw: bytes) -> bytes:
    """Replace XML-invalid character references emitted for broken glyphs.

    MuPDF writes the literal glyph code point into ``<char c=...>``; a form
    with a damaged ToUnicode map can therefore produce ``&#0;`` or another
    XML-illegal reference that makes a strict parser fail. The glyph is
    replaced by a space so the line geometry survives; the label text is
    marked by the replacement but not silently dropped.
    """

    def replace(match: re.Match[bytes]) -> bytes:
        token = match.group(1)
        try:
            if token.startswith(b"x"):
                value = int(token[1:], 16)
            else:
                value = int(token)
        except ValueError:
            return b" "
        if _valid_xml_codepoint(value):
            return match.group(0)
        return b" "

    sanitized = _CHAR_REF_RE.sub(replace, raw)
    return _INVALID_XML_BYTES_RE.sub(b" ", sanitized)


def text_runs(xml_page: ElementTree.Element) -> list[dict[str, Any]]:
    """Split MuPDF stext char quads into phrase runs per line.

    A run breaks when the horizontal gap between consecutive glyphs exceeds
    ``max(3 pt, 0.8 * font size)``; that separates table columns while keeping
    words and inline blanks together. Text is the exact char sequence with
    surrounding whitespace stripped.
    """
    runs: list[dict[str, Any]] = []
    for line_index, line in enumerate(xml_page.iter("line")):
        size = 10.0
        for font in line.iter("font"):
            try:
                size = float(font.get("size", "10"))
            except (TypeError, ValueError):
                size = 10.0
        chars: list[tuple[float, float, float, float, str]] = []
        for char in line.iter("char"):
            quad = [float(value) for value in char.get("quad", "").split()]
            if len(quad) != 8:
                continue
            chars.append(
                (
                    min(quad[0], quad[2], quad[4], quad[6]),
                    min(quad[1], quad[3], quad[5], quad[7]),
                    max(quad[0], quad[2], quad[4], quad[6]),
                    max(quad[1], quad[3], quad[5], quad[7]),
                    char.get("c", ""),
                )
            )
        if not chars:
            continue
        current: list[tuple[float, float, float, float, str]] = []

        def flush() -> None:
            nonlocal current
            if not current:
                return
            text = "".join(char[4] for char in current).strip()
            if text:
                runs.append(
                    {
                        "text": text,
                        "lineIndex": line_index,
                        "fontSize": size,
                        "rect": (
                            min(char[0] for char in current),
                            min(char[1] for char in current),
                            max(char[2] for char in current),
                            max(char[3] for char in current),
                        ),
                    }
                )
            current = []

        for char in chars:
            if current and char[0] - current[-1][2] > max(3.0, 0.8 * size):
                flush()
            current.append(char)
        flush()
    counts: dict[int, int] = {}
    for run in runs:
        counts[run["lineIndex"]] = counts.get(run["lineIndex"], 0) + 1
    for run in runs:
        run["lineRunCount"] = counts[run["lineIndex"]]
    return runs


def _has_letters(text: str) -> bool:
    return sum(1 for char in text if char.isalpha()) >= MIN_LABEL_LETTERS


def _label_candidate(
    relation: str,
    run: dict[str, Any],
    distance: float,
    score: float,
    overlap: float,
    spans: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    rect = run["rect"]
    span_list = spans or [{"text": run["text"], "rect": _rect_dict(*rect)}]
    return {
        "text": "\n".join(span["text"] for span in span_list),
        "relation": relation,
        "rect": _rect_dict(*rect),
        "spans": span_list,
        "distancePt": _round(distance),
        "overlap": _round(min(1.0, max(0.0, overlap))),
        "score": _round(score),
        "lineIndex": run["lineIndex"],
        "_run": id(run),
        "_fontSize": float(run.get("fontSize", 0.0)),
    }


def label_candidates(
    widget: tuple[float, float, float, float],
    runs: list[dict[str, Any]],
    *,
    row_caption_radius: float | None = None,
) -> list[dict[str, Any]]:
    """Build geometric label candidates (left/above/inside/right/below).

    ``row_caption_radius`` widens the accepted same-row left/right distance.
    It is used as a fallback for a field that has no label at all, so that a
    visible caption printed beside its box is still accepted.
    """
    wx0, wy0, wx1, wy1 = widget
    ww = wx1 - wx0
    wh = wy1 - wy0
    candidates: list[dict[str, Any]] = []
    for run in runs:
        if not _has_letters(run["text"]):
            continue
        x0, y0, x1, y1 = run["rect"]
        rw = x1 - x0
        rh = y1 - y0
        ox = _overlap(x0, x1, wx0, wx1)
        oy = _overlap(y0, y1, wy0, wy1)
        same_row = oy >= 0.45 * min(wh, rh) and wh > 0
        left_gap = wx0 - x1
        if x1 <= wx0 + 1.5 and same_row:
            left_limit = max(20.0, 0.55 * wh + 8.0)
            if row_caption_radius is not None:
                left_limit = max(left_limit, row_caption_radius)
            if left_gap <= left_limit:
                score = 0.95 / (1.0 + max(0.0, left_gap) / 8.0)
                candidates.append(("left", run, max(0.0, left_gap), score, 1.0, None))
        right_gap = x0 - wx1
        if x0 >= wx1 - 1.5 and same_row:
            right_limit = max(8.0, 0.25 * wh + 4.0)
            if row_caption_radius is not None:
                right_limit = max(right_limit, row_caption_radius)
            if right_gap <= right_limit:
                score = 0.90 / (1.0 + max(0.0, right_gap) / 8.0)
                candidates.append(("right", run, max(0.0, right_gap), score, 1.0, None))
        above_gap = wy0 - y1
        # A printed label baseline often dips a few points into the widget box;
        # accept that as "above" while the run centre stays above the widget
        # centre, and never let it also count as the same row on the left.
        above_ok = y1 <= wy0 + max(2.5, 0.4 * rh) and (y0 + y1) / 2 < (wy0 + wy1) / 2
        if above_ok and above_gap <= max(60.0, 1.2 * max(wh, rh)):
            overlap = ox / min(rw, ww) if min(rw, ww) > 0 else 0.0
            required = 0.50 if ww >= 80.0 else (0.40 if ww >= 50.0 else 0.25)
            if overlap >= required:
                score = 1.00 * overlap / (1.0 + max(0.0, above_gap) / 32.0)
                candidates.append(("above", run, max(0.0, above_gap), score, overlap, None))
        # Table column headers repeat over several rows and sit far above the
        # lower rows. Accept a run from above when it lies inside this field's
        # column band (starts at the widget's left edge and does not spill past
        # its right edge); wide section titles are rejected by the band.
        if (
            above_ok
            and max(60.0, 1.2 * max(wh, rh)) < above_gap <= 260.0
            and wx0 - 10.0 <= x0
            and x1 <= wx1 + 8.0
        ):
            overlap = ox / min(rw, ww) if min(rw, ww) > 0 else 0.0
            if overlap >= 0.5:
                score = 0.55 * overlap / (1.0 + above_gap / 200.0)
                candidates.append(("group-header", run, above_gap, score, overlap, None))
        below_gap = y0 - wy1
        if y0 >= wy1 - 2.0 and below_gap <= max(12.0, 0.5 * wh):
            overlap = ox / min(rw, ww) if min(rw, ww) > 0 else 0.0
            if overlap >= 0.25:
                score = 0.45 * overlap / (1.0 + max(0.0, below_gap) / 8.0)
                candidates.append(("below", run, max(0.0, below_gap), score, overlap, None))
        if x0 >= wx0 - 1.0 and x1 <= wx1 + 1.0 and y0 >= wy0 - 1.0 and y1 <= wy1 + 1.0:
            candidates.append(("inside", run, 0.0, 0.35, 1.0, None))
    return candidates


def attach_group_headers(
    per_field: list[list[dict[str, Any]]],
) -> None:
    """Mark an above-run as a group header when it labels two or more fields."""
    counts: dict[int, int] = {}
    runs: dict[int, dict[str, Any]] = {}
    for candidates in per_field:
        for candidate in candidates:
            if candidate[0] in ("above", "group-header"):
                key = candidate[1]["lineIndex"], tuple(round(v, 2) for v in candidate[1]["rect"])
                counts[key] = counts.get(key, 0) + 1
                runs[key] = candidate[1]
    for candidates in per_field:
        for index, candidate in enumerate(candidates):
            if candidate[0] != "above":
                continue
            key = candidate[1]["lineIndex"], tuple(round(v, 2) for v in candidate[1]["rect"])
            if counts.get(key, 0) >= 2:
                relation, run, distance, score, overlap, spans = candidate
                candidates[index] = ("group-header", run, distance, score * 0.70, overlap, spans)


def claim_option_captions(
    types: list[str],
    per_field: list[list[dict[str, Any]]],
    *,
    radius: float = 20.0,
) -> None:
    """Give a same-row run to the option square it is the caption of.

    Official forms print an option caption to the right of its tick box. The
    same run is also geometrically a left candidate of the next box in the
    row. Without ownership, the next box can capture its neighbour's caption
    (systematic in the paired Geschlecht options). A run that is a right
    caption of one option is therefore removed from the left candidates of
    every other option.
    """
    claimed: set[tuple[int, tuple[float, ...]]] = set()
    for gt_type, candidates in zip(types, per_field):
        if gt_type not in ("checkbox", "radio"):
            continue
        for relation, run, distance, _score, _overlap, _spans in candidates:
            if relation == "right" and distance <= radius:
                claimed.add(_run_key(run))
    if not claimed:
        return
    for gt_type, candidates in zip(types, per_field):
        if gt_type not in ("checkbox", "radio"):
            continue
        candidates[:] = [
            candidate
            for candidate in candidates
            if not (
                candidate[0] == "left" and _run_key(candidate[1]) in claimed
            )
        ]


def contiguous_header_block(
    headers: list[dict[str, Any]],
    anchor: dict[str, Any],
    *,
    max_lines: int = 4,
) -> list[dict[str, Any]]:
    """Return the stacked printed header block around ``anchor``.

    Only lines that touch the anchor (gap at most 1.7 line heights) are part
    of the same block, and at most four lines are joined. A dense page column
    or a section title far above the field is never pulled in.
    """
    x0 = anchor[1]["rect"][0]
    column = [
        candidate
        for candidate in headers
        if abs(candidate[1]["rect"][0] - x0) <= 6.0
    ]
    column.sort(key=lambda candidate: candidate[1]["rect"][1])
    index = column.index(anchor)
    anchor_rect = anchor[1]["rect"]
    line_height = max(1.0, anchor_rect[3] - anchor_rect[1])
    block = [anchor]
    top = anchor_rect[1]
    bottom = anchor_rect[3]
    cursor = index - 1
    while cursor >= 0 and len(block) < max_lines:
        previous = column[cursor]
        previous_rect = previous[1]["rect"]
        if top - previous_rect[3] > 1.7 * line_height:
            break
        block.insert(0, previous)
        top = previous_rect[1]
        cursor -= 1
    cursor = index + 1
    while cursor < len(column) and len(block) < max_lines:
        following = column[cursor]
        following_rect = following[1]["rect"]
        if following_rect[1] - bottom > 1.7 * line_height:
            break
        block.append(following)
        bottom = following_rect[3]
        cursor += 1
    return block


def option_subheader_keys(
    types: list[str],
    per_field: list[list[dict[str, Any]]],
    rects: list[dict[str, Any]],
    *,
    max_distance: float = 35.0,
) -> set[tuple[int, tuple[float, ...]]]:
    """Return runs that are a header of an option control in this column.

    Such a run labels the tick-box rows below it. A free-text cell in the same
    column belongs to the column header above that control sub-header, not to
    the sub-header itself (Wohngeld ``Familienstand`` vs ``Geschlecht``).
    The run must actually sit over the option widget; a header elsewhere on
    the page is not a sub-header of this control.
    """
    keys: set[tuple[int, tuple[float, ...]]] = set()
    for gt_type, candidates, rect in zip(types, per_field, rects):
        if gt_type not in ("checkbox", "radio"):
            continue
        wx0 = rect["xPt"]
        wx1 = wx0 + rect["widthPt"]
        for relation, run, distance, _score, _row_overlap, _spans in candidates:
            if relation not in ("above", "group-header") or distance > max_distance:
                continue
            x0, _y0, x1, _y1 = run["rect"]
            # A column sub-header is a short caption over the box, not a wide
            # paragraph or section title that happens to cross the column.
            if x1 - x0 > 160.0 or abs(x0 - wx0) > 40.0:
                continue
            overlap = _overlap(x0, x1, wx0, wx1)
            if overlap >= 0.3 * min(x1 - x0, wx1 - wx0):
                keys.add(_run_key(run))
    return keys


def _run_key(run: dict[str, Any]) -> tuple[int, tuple[float, ...]]:
    return (run["lineIndex"], tuple(round(v, 2) for v in run["rect"]))


def extend_multiline(
    candidate: dict[str, Any],
    runs: list[dict[str, Any]],
    reserved: set[tuple[int, tuple[float, ...]]] | None = None,
) -> dict[str, Any]:
    """Join stacked lines that continue the same label block.

    Above/header candidates may prepend up to two lines above the base line;
    every relation may append a hyphenated continuation below it.
    """
    allow_prepend = candidate["relation"] in ("above", "group-header")
    rect = _rect_tuple(candidate["rect"])
    spans = list(candidate["spans"])
    line_height = max(1.0, rect[3] - rect[1])
    base_width = max(1.0, rect[2] - rect[0])
    base_size = float(candidate.get("_fontSize", 0.0))
    current_top = rect[1]
    used = {candidate["lineIndex"]}
    for _ in range(2 if allow_prepend else 0):
        best = None
        for run in runs:
            if run["lineIndex"] in used or not _has_letters(run["text"]):
                continue
            if reserved and _run_key(run) in reserved:
                continue
            x0, y0, x1, y1 = run["rect"]
            gap = current_top - y1
            if gap < -1.0 or gap > 1.7 * line_height:
                continue
            if run["text"].rstrip().endswith("."):
                continue
            if base_size and abs(run["fontSize"] - base_size) > 1.0:
                continue
            # A wrapped label keeps a comparable line width. A long paragraph
            # line above a short label ("Name") must not be swallowed.
            if (x1 - x0) > max(3.0 * base_width, 160.0):
                continue
            overlap = _overlap(x0, x1, rect[0], rect[2])
            if overlap < 0.6 * min(x1 - x0, rect[2] - rect[0]):
                continue
            if best is None or y1 > best[1][3]:
                best = (run, run["rect"])
        if best is None:
            break
        run = best[0]
        spans.insert(0, {"text": run["text"], "rect": _rect_dict(*run["rect"])})
        used.add(run["lineIndex"])
        current_top = run["rect"][1]
    # A truncated header often ends with a hyphen and continues below
    # ("Staatsange-" + "hörigkeit"). Join that continuation line.
    while True:
        last = spans[-1]
        tail = last["text"].rstrip()
        # Only a word broken at the margin joins: a soft hyphen or a hyphen
        # directly after a letter. A spaced dash in a title is not a
        # continuation cue.
        if not (tail.endswith("\u00ad") or re.search(r"[^\s]-$", tail)):
            break
        last_rect = _rect_tuple(last["rect"])
        continuation = None
        for run in runs:
            if run["lineIndex"] in used or not _has_letters(run["text"]):
                continue
            if reserved and _run_key(run) in reserved:
                continue
            x0, y0, x1, y1 = run["rect"]
            gap = y0 - last_rect[3]
            if gap < -1.0 or gap > 1.7 * line_height:
                continue
            if not run["text"].lstrip()[:1].islower():
                continue
            if base_size and abs(run["fontSize"] - base_size) > 1.5:
                continue
            overlap = _overlap(x0, x1, last_rect[0], last_rect[2])
            if overlap < 0.6 * min(x1 - x0, last_rect[2] - last_rect[0]):
                continue
            if continuation is None or y0 < continuation[1][1]:
                continuation = (run, run["rect"])
        if continuation is None:
            break
        run = continuation[0]
        spans.append({"text": run["text"], "rect": _rect_dict(*run["rect"])})
        used.add(run["lineIndex"])
        line_height = max(1.0, run["rect"][3] - run["rect"][1])
    if len(spans) > 1:
        candidate = dict(candidate)
        candidate["text"] = "\n".join(span["text"] for span in spans)
        candidate["spans"] = spans
        candidate["rect"] = _rect_dict(
            min(span["rect"]["xPt"] for span in spans),
            min(span["rect"]["yPt"] for span in spans),
            max(span["rect"]["xPt"] + span["rect"]["widthPt"] for span in spans),
            max(span["rect"]["yPt"] + span["rect"]["heightPt"] for span in spans),
        )
    return candidate


def choose_label(
    candidates: list[tuple[str, dict[str, Any], float, float, float, list[dict[str, Any]] | None]],
    runs: list[dict[str, Any]],
    *,
    reserved: set[tuple[int, tuple[float, ...]]] | None = None,
    prefer_same_row: bool = False,
    topmost_header: bool = False,
) -> tuple[dict[str, Any] | None, list[dict[str, Any]], bool]:
    """Pick the label candidate and keep other candidates visible.

    ``prefer_same_row`` is used for checkbox fields: a left/right option on the
    widget's own row is the option text, while a group header above the row is
    only the question. A same-row option that clears ``LABEL_MIN_SCORE`` is
    ranked first, and its header competitor still makes the choice ambiguous.
    """
    ranked = []
    for relation, run, distance, score, overlap, spans in candidates:
        if reserved and _run_key(run) in reserved:
            continue
        candidate = extend_multiline(
            _label_candidate(relation, run, distance, score, overlap, spans),
            runs,
            reserved,
        )
        ranked.append(candidate)
    if topmost_header:
        # A stacked column header is read from its first line. The nearest
        # subsections below it may belong to another control (the tick-box
        # sub-header inside a column); the topmost header block names the
        # whole column. Longer candidates at the same top line are the full
        # multi-line header.
        ranked.sort(
            key=lambda item: (
                item["rect"]["yPt"],
                -len(item["spans"]),
                -len(item["text"]),
                item["text"],
                item["lineIndex"],
            )
        )
    elif prefer_same_row:
        ranked.sort(
            key=lambda item: (
                0
                if item["relation"] in ("left", "right")
                and item["score"] >= LABEL_MIN_SCORE
                else 1,
                -item["score"],
                item["text"],
                item["lineIndex"],
            )
        )
    else:
        ranked.sort(key=lambda item: (-item["score"], item["text"], item["lineIndex"]))
    trimmed = ranked[:MAX_LABEL_CANDIDATES]
    for item in trimmed:
        item.pop("_run", None)
        item.pop("_fontSize", None)
    chosen = (
        trimmed[0]
        if trimmed and (topmost_header or trimmed[0]["score"] >= LABEL_MIN_SCORE)
        else None
    )
    ambiguous = False
    if chosen is not None:
        # Any visible competitor can make the choice ambiguous, not only the
        # second ranked one: preferring a same-row option can push the strong
        # group header to third place.
        ambiguous = any(
            item["text"] != chosen["text"]
            and item["score"] >= AMBIGUOUS_RATIO * chosen["score"]
            for item in trimmed[1:]
        )
    return chosen, trimmed, ambiguous


# --------------------------------------------------------------------------
# Vector evidence
# --------------------------------------------------------------------------

def _trace_shapes(reference: dict[str, Any]) -> dict[int, list[dict[str, Any]]]:
    shapes: dict[int, list[dict[str, Any]]] = {}
    for page in reference.get("vectors", {}).get("pages", []):
        items: list[dict[str, Any]] = []
        for rect in page.get("rects", []):
            items.append(
                {
                    "kind": "stroke-rect" if rect.get("kind") == "stroke" else "fill-rect",
                    "rect": tuple(rect["bbox"]),
                    "lineWidth": rect.get("strokeWidth"),
                }
            )
        for line in page.get("writingLines", []):
            bbox = line["bbox"]
            items.append(
                {
                    "kind": "writing-line",
                    "rect": (bbox[0], bbox[1], bbox[2], bbox[3]),
                    "lineWidth": line.get("lineWidth"),
                }
            )
        shapes[int(page["page"])] = items
    return shapes


def vector_match(
    widget: tuple[float, float, float, float],
    shapes: list[dict[str, Any]],
) -> dict[str, Any] | None:
    area = max(0.0, widget[2] - widget[0]) * max(0.0, widget[3] - widget[1])
    best = None
    for shape in shapes:
        candidate = shape["rect"]
        width = candidate[2] - candidate[0]
        height = candidate[3] - candidate[1]
        candidate_area = max(0.0, width) * max(0.0, height)
        iou = _iou(widget, candidate)
        containment = _containment(widget, candidate)
        distance = _center_distance(widget, candidate)
        accepted = False
        if iou >= VECTOR_IOU_MIN:
            accepted = True
        elif (
            candidate_area > 0
            and candidate_area <= 1.5 * area
            and containment >= VECTOR_CONTAINMENT_MIN
            and distance <= max(4.0, 0.08 * max(widget[2] - widget[0], widget[3] - widget[1]))
        ):
            accepted = True
        elif (
            area > 0
            and area <= 1.5 * candidate_area
            and containment >= VECTOR_CONTAINMENT_MIN
            and distance <= 4.0
        ):
            accepted = True
        if shape["kind"] == "writing-line":
            overlap = _overlap(widget[0], widget[2], candidate[0], candidate[2])
            if (
                candidate[1] >= widget[1] - 3.0
                and candidate[3] <= widget[3] + 3.0
                and overlap >= 0.6 * min(widget[2] - widget[0], width)
                and width >= 20.0
            ):
                accepted = True
        if not accepted:
            continue
        score = (iou, containment, -distance)
        if best is None or score > best[0]:
            best = (score, shape, iou, containment, distance)
    if best is None:
        return None
    _, shape, iou, containment, distance = best
    evidence = {
        "kind": shape["kind"],
        "rect": _rect_dict(*shape["rect"]),
        "iou": _round(iou),
        "containment": _round(containment),
        "distancePt": _round(distance),
    }
    if shape.get("lineWidth") is not None:
        evidence["lineWidth"] = _round(shape["lineWidth"])
    return evidence


def printed_checkbox_squares(shapes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Conservative print-only tick-box rule (same as the T403 GT v2 rule).

    A closed stroke rectangle with 0.72/0.75 pt line width, 4-14 pt sides and
    near-equal width/height is a printed tick box. It is used only for forms
    without AcroForm widgets and is marked ``vector-only``.
    """
    squares = []
    for shape in shapes:
        if shape["kind"] != "stroke-rect":
            continue
        if shape.get("lineWidth") not in (0.72, 0.75):
            continue
        x0, y0, x1, y1 = shape["rect"]
        width = x1 - x0
        height = y1 - y0
        if 4.0 <= width <= 14.0 and 4.0 <= height <= 14.0 and abs(width - height) <= 0.25:
            squares.append(shape)
    deduped: list[dict[str, Any]] = []
    for square in squares:
        if all(_iou(square["rect"], kept["rect"]) < VECTOR_IOU_MIN for kept in deduped):
            deduped.append(square)
    return deduped


# --------------------------------------------------------------------------
# Document assembly
# --------------------------------------------------------------------------

def _manifest_entry(manifest: dict[str, Any], sha256: str) -> dict[str, Any]:
    for entry in manifest.get("entries", []):
        if entry.get("sha256") == sha256:
            return entry
    raise ExtractionError(f"PDF sha256 {sha256[:12]} is not in the corpus manifest")


def _group_name(field: dict[str, Any], sibling_count: dict[str, int]) -> str | None:
    name = str(field.get("fullname") or "")
    if not name:
        return None
    if sibling_count.get(name, 0) > 1:
        return name
    prefix = name.split(".", 1)[0]
    if prefix != name and sibling_count.get(prefix, 0) > 1:
        return prefix
    return None


def _field_id(page: int, kind: str, ordinal: int) -> str:
    return f"p{page + 1:02d}-{kind}-{ordinal:03d}"


def extract_document(
    pdf: Path,
    manifest_path: Path,
    *,
    sealed: bool = False,
) -> dict[str, Any]:
    for tool in REQUIRED_TOOLS:
        if not shutil.which(tool):
            raise ToolUnavailable(f"{tool} is required for ground-truth extraction")
    data = pdf.read_bytes()
    sha256 = hashlib.sha256(data).hexdigest()
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    entry = _manifest_entry(manifest, sha256)

    pages_payload = _qpdf_json(pdf, "pages")
    page_refs = [page["object"] for page in pages_payload.get("pages", [])]
    if len(page_refs) != int(entry["pageCount"]):
        raise ExtractionError(
            f"qpdf pages={len(page_refs)} but manifest pageCount={entry['pageCount']}"
        )
    geometries = [page_geometry(pdf, reference) for reference in page_refs]

    fields_payload = acroform_fields(pdf)
    sibling_count: dict[str, int] = {}
    for field in fields_payload:
        name = str(field.get("fullname") or "")
        if name:
            sibling_count[name] = sibling_count.get(name, 0) + 1
            prefix = name.split(".", 1)[0]
            sibling_count[prefix] = sibling_count.get(prefix, 0) + 1

    reference_dir = tempfile.mkdtemp(prefix="fex-de-gt-")
    try:
        reference_output = Path(reference_dir) / "reference.json"
        _run(
            [
                sys.executable,
                str(Path(__file__).with_name("extract_reference.py")),
                "--pdf",
                str(pdf),
                "--output",
                str(reference_output),
                "--manifest",
                str(manifest_path),
            ]
        )
        reference = json.loads(reference_output.read_text(encoding="utf-8"))
        text_xml = Path(reference_dir) / "stext.xml"
        _run(["mutool", "draw", "-F", "stext", "-o", str(text_xml), str(pdf)])
        try:
            root = ElementTree.fromstring(sanitize_stext_xml(text_xml.read_bytes()))
        except ElementTree.ParseError as error:
            raise ExtractionError(f"mutool stext XML is malformed: {error}") from error
        xml_pages = root.findall("page")
        if len(xml_pages) != len(geometries):
            raise ExtractionError(
                f"stext pages={len(xml_pages)} but pages={len(geometries)}"
            )
        runs_by_page = {index: text_runs(page) for index, page in enumerate(xml_pages)}
        shapes_by_page = _trace_shapes(reference)
    finally:
        shutil.rmtree(reference_dir, ignore_errors=True)

    # Raw widget inspection.
    widgets: list[dict[str, Any]] = []
    for field in fields_payload:
        object_ref = str(field.get("annotation", {}).get("object", ""))
        if not object_ref:
            continue
        raw = _qpdf_object(pdf, object_ref)
        rect = _parse_rect(raw)
        page_index = field.get("pageposfrom1")
        page_index = int(page_index) - 1 if page_index else None
        widgets.append(
            {
                "field": field,
                "object": object_ref,
                "rect_raw": rect,
                "annotationFlags": field.get("annotation", {}).get("annotationflags"),
                "action": _action_kind(raw),
                "calculation": _has_calculation(raw),
                "pageIndex": page_index,
            }
        )

    page_widgets: dict[int, list[dict[str, Any]]] = {index: [] for index in range(len(geometries))}
    excluded: list[dict[str, Any]] = []
    for widget in widgets:
        page_index = widget["pageIndex"]
        if page_index is None or not (0 <= page_index < len(geometries)):
            raise ExtractionError(f"widget {widget['object']} has no page position")
        field = widget["field"]
        gt_type, kind = classify_field(field, action=widget["action"])
        geometry = geometries[page_index]
        display = None
        if widget["rect_raw"] is not None:
            display = display_rect(
                widget["rect_raw"],
                rotation=geometry["rotation"],
                crop_box=tuple(geometry["cropBox"]),
            )
        rect_value = _rect_dict(*display) if display else None
        flags = widget["annotationFlags"]
        flags = int(flags) if flags is not None else None
        reason = None
        details = None
        if flags is not None and flags & 0x02:
            reason, details = "hidden", "annotation /F Hidden bit set"
        elif flags is not None and flags & 0x01:
            reason, details = "hidden", "annotation /F Invisible bit set"
        elif flags is not None and flags & 0x20:
            reason, details = "screen-only", "annotation /F NoView bit set"
        elif kind == "pushbutton" or widget["action"] in ("reset", "submit"):
            reason = "pushbutton"
            details = f"action={widget['action']}" if widget["action"] else "no fill semantics"
        elif widget["calculation"]:
            reason, details = "calculation-helper", "calculation action without fill semantics"
        elif rect_value is None or rect_value["widthPt"] < 0.5 or rect_value["heightPt"] < 0.5:
            reason, details = "zero-size", "widget rect missing or below 0.5 pt"
        elif display is not None and not _within_page(display, geometry):
            reason = "out-of-page"
            details = (
                f"display rect {tuple(round(v, 2) for v in display)} is outside "
                f"page box 0,0,{geometry['widthPt']},{geometry['heightPt']}"
            )
        if reason:
            excluded.append(
                {
                    "object": widget["object"],
                    "fieldName": field.get("fullname"),
                    "type": kind or "unknown",
                    "pageIndex": page_index,
                    "rect": rect_value,
                    "excludeReason": reason,
                    "annotationFlags": flags,
                    "fieldFlags": field.get("fieldflags"),
                    "details": details,
                }
            )
            continue
        widget["gtType"] = gt_type
        widget["kind"] = kind
        widget["rect"] = rect_value
        page_widgets[page_index].append(widget)

    # Labels and field records.
    fields: list[dict[str, Any]] = []
    for page_index in range(len(geometries)):
        page_items = page_widgets[page_index]
        runs = runs_by_page.get(page_index, [])
        page_items.sort(
            key=lambda item: (
                item["rect"]["yPt"],
                item["rect"]["xPt"],
                item["object"],
            )
        )
        counters: dict[str, int] = {}
        for widget in page_items:
            widget["_candidates"] = label_candidates(_rect_tuple(widget["rect"]), runs)
        attach_group_headers([widget["_candidates"] for widget in page_items])
        page_types = [widget["gtType"] for widget in page_items]
        per_field = [widget["_candidates"] for widget in page_items]
        claim_option_captions(page_types, per_field)
        option_subheaders = option_subheader_keys(
            page_types, per_field, [widget["rect"] for widget in page_items]
        )
        option_caption_keys: set[tuple[int, tuple[float, ...]]] = set()
        for widget, gt_type in zip(page_items, page_types):
            if gt_type not in ("checkbox", "radio"):
                continue
            for relation, run, distance, _score, _row_overlap, _spans in widget["_candidates"]:
                if relation in ("left", "right", "inside") and distance <= 20.0:
                    option_caption_keys.add(_run_key(run))
        # Tick-box option labels are reserved so the same printed option word
        # cannot become the label of a neighbouring text cell.
        reserved: set[tuple[int, tuple[float, ...]]] = set()
        for widget in page_items:
            if widget["gtType"] not in ("checkbox", "radio"):
                continue
            for relation, run, distance, _score, _row_overlap, _spans in widget["_candidates"]:
                if relation in ("left", "right") and distance <= 12.0:
                    reserved.add(_run_key(run))
        for widget in page_items:
            blocked = reserved if widget["gtType"] not in ("checkbox", "radio") else None
            candidates = widget["_candidates"]
            topmost_header = False
            if widget["gtType"] not in ("checkbox", "radio"):
                headers = [
                    candidate
                    for candidate in candidates
                    if candidate[0] in ("above", "group-header")
                    and _run_key(candidate[1]) not in option_caption_keys
                ]
                if headers:
                    # The label block that governs this cell is the one whose
                    # nearest line is closest to the cell.
                    anchor = min(
                        headers,
                        key=lambda candidate: (
                            candidate[2],
                            -candidate[3],
                            candidate[1]["text"],
                        ),
                    )
                    block = contiguous_header_block(headers, anchor)
                    subheader_y = [
                        candidate[1]["rect"][1]
                        for candidate in block
                        if _run_key(candidate[1]) in option_subheaders
                    ]
                    if subheader_y:
                        lowest_subheader = max(subheader_y)
                        stack = [
                            candidate
                            for candidate in block
                            if _run_key(candidate[1]) not in option_subheaders
                        ]
                        if stack and any(
                            candidate[1]["rect"][1] < lowest_subheader - 1.0
                            for candidate in stack
                        ):
                            candidates = stack
                            topmost_header = True

            chosen, trimmed, ambiguous = choose_label(
                candidates,
                runs,
                reserved=blocked,
                prefer_same_row=widget["gtType"] in ("checkbox", "radio"),
                topmost_header=topmost_header,
            )
            if chosen is None and widget["gtType"] in ("checkbox", "radio"):
                # A visible caption beside a box the extractor otherwise left
                # unlabelled: accept a wider same-row distance, right first.
                relaxed = [
                    candidate
                    for candidate in label_candidates(
                        _rect_tuple(widget["rect"]),
                        runs,
                        row_caption_radius=24.0,
                    )
                    if candidate[0] in ("left", "right")
                ]
                if relaxed:
                    chosen, trimmed, ambiguous = choose_label(
                        relaxed, runs, prefer_same_row=True
                    )
            if chosen is None:
                label_verification = "none"
            elif ambiguous:
                label_verification = "ambiguous"
            else:
                label_verification = "text-confirmed"
            evidence = vector_match(
                _rect_tuple(widget["rect"]), shapes_by_page.get(page_index + 1, [])
            )
            verification = (
                "widget-rect+vector-confirmed"
                if evidence
                else "widget-rect+text-confirmed"
                if chosen
                else "unverified"
            )
            kind = TYPE_ABBREVIATION.get(widget["gtType"], "field")
            counters[kind] = counters.get(kind, 0) + 1
            fields.append(
                {
                    "id": _field_id(page_index, kind, counters[kind]),
                    "type": widget["gtType"],
                    "fieldName": widget["field"].get("fullname"),
                    "pageIndex": page_index,
                    "rect": widget["rect"],
                    "labelRequired": True,
                    "labelRequiredBasis": "paper-field-rule",
                    "label": chosen["text"] if chosen else None,
                    "labels": trimmed,
                    "labelAmbiguous": ambiguous,
                    "labelVerification": label_verification,
                    "group": _group_name(widget["field"], sibling_count),
                    "source": {
                        "kind": "acroform-widget",
                        "object": widget["object"],
                        "fieldName": widget["field"].get("fullname"),
                        "fieldType": widget["field"].get("fieldtype"),
                        "fieldFlags": widget["field"].get("fieldflags"),
                        "widgetFlags": int(widget["annotationFlags"]) if widget["annotationFlags"] is not None else None,
                        "parentObject": widget["field"].get("parent"),
                    },
                    "verification": verification,
                    "vectorEvidence": evidence,
                    "notes": None,
                }
            )

    # Print-only fallback: conservative printed tick boxes.
    vector_only_fields: list[dict[str, Any]] = []
    if not fields_payload:
        for page_index in range(len(geometries)):
            runs = runs_by_page.get(page_index, [])
            squares = printed_checkbox_squares(shapes_by_page.get(page_index + 1, []))
            squares.sort(key=lambda item: (item["rect"][1], item["rect"][0]))
            for ordinal, square in enumerate(squares, start=1):
                rect = _rect_dict(*square["rect"])
                candidates = label_candidates(_rect_tuple(rect), runs)
                chosen, trimmed, ambiguous = choose_label(
                    candidates, runs, prefer_same_row=True
                )
                if chosen is None:
                    label_verification = "none"
                elif ambiguous:
                    label_verification = "ambiguous"
                else:
                    label_verification = "text-confirmed"
                vector_only_fields.append(
                    {
                        "id": _field_id(page_index, "check", ordinal),
                        "type": "checkbox",
                        "fieldName": None,
                        "pageIndex": page_index,
                        "rect": rect,
                        "labelRequired": True,
                        "labelRequiredBasis": "print-only-vector",
                        "label": chosen["text"] if chosen else None,
                        "labels": trimmed,
                        "labelAmbiguous": ambiguous,
                        "labelVerification": label_verification,
                        "group": None,
                        "source": {
                            "kind": "printed-vector-box",
                            "object": None,
                            "fieldName": None,
                            "fieldType": None,
                            "fieldFlags": None,
                            "widgetFlags": None,
                            "parentObject": None,
                        },
                        "verification": "vector-only",
                        "vectorEvidence": {
                            "kind": "stroke-rect",
                            "rect": rect,
                            "iou": 1.0,
                            "containment": 1.0,
                            "distancePt": 0.0,
                            **(
                                {"lineWidth": square["lineWidth"]}
                                if square.get("lineWidth") is not None
                                else {}
                            ),
                        },
                        "notes": "print-only form: printed tick box without AcroForm widget",
                    }
                )
        fields = vector_only_fields

    fields.sort(key=lambda item: (item["pageIndex"], item["rect"]["yPt"], item["rect"]["xPt"], item["id"]))

    verification_counts = {
        "widget-rect+vector-confirmed": 0,
        "widget-rect+text-confirmed": 0,
        "vector-only": 0,
        "unverified": 0,
    }
    label_verification_counts = {key: 0 for key in LABEL_VERIFICATION}
    type_counts: dict[str, int] = {}
    ambiguous_count = 0
    label_assigned = 0
    for field in fields:
        verification_counts[field["verification"]] += 1
        label_verification_counts[field["labelVerification"]] += 1
        type_counts[field["type"]] = type_counts.get(field["type"], 0) + 1
        ambiguous_count += 1 if field["labelAmbiguous"] else 0
        label_assigned += 1 if field["label"] else 0
    excluded_counts = {
        "pushbutton": 0,
        "hidden": 0,
        "screen-only": 0,
        "zero-size": 0,
        "calculation-helper": 0,
        "out-of-page": 0,
    }
    for item in excluded:
        excluded_counts[item["excludeReason"]] += 1
    by_page = []
    for page_index in range(len(geometries)):
        by_page.append(
            {
                "pageIndex": page_index,
                "widgets": sum(
                    1
                    for widget in widgets
                    if widget["pageIndex"] == page_index
                    and widget["object"] not in {item["object"] for item in excluded}
                ),
                "fields": sum(1 for field in fields if field["pageIndex"] == page_index),
            }
        )

    pages = []
    for page_index, geometry in enumerate(geometries):
        pages.append(
            {
                "index": page_index,
                "widthPt": geometry["widthPt"],
                "heightPt": geometry["heightPt"],
                "rotation": geometry["rotation"],
                "mediaBox": geometry["mediaBox"],
                "cropBox": geometry["cropBox"],
                "textRunCount": len(runs_by_page.get(page_index, [])),
                "vectorRectCount": len(
                    [s for s in shapes_by_page.get(page_index + 1, []) if s["kind"] != "writing-line"]
                ),
                "writingLineCount": len(
                    [s for s in shapes_by_page.get(page_index + 1, []) if s["kind"] == "writing-line"]
                ),
            }
        )

    versions = tool_versions()
    document = {
        "schemaVersion": SCHEMA_VERSION,
        "kind": KIND,
        "form": {
            "id": entry["id"],
            "family": entry["family"],
            "split": entry["split"],
            "title": entry["title"],
            "sha256": sha256,
            "pageCount": len(geometries),
            "pageSize": {
                "widthPt": geometries[0]["widthPt"],
                "heightPt": geometries[0]["heightPt"],
            },
            "rotation": geometries[0]["rotation"],
            "holdoutSealed": bool(sealed or entry["split"] == "holdout"),
            "corpusVersion": manifest.get("corpusVersion", ""),
            "manifestSchemaVersion": manifest.get("schemaVersion", ""),
            "localPath": entry["localPath"],
            "containsPersonalData": False,
        },
        "source": {
            "extractor": "tools/corpus/fex-de/extract_ground_truth.py",
            "extractorVersion": EXTRACTOR_VERSION,
            "tools": versions,
            "evidence": [
                "acroform-qpdf-json",
                "acroform-widget-rect-qpdf-show-object",
                "mupdf-stext-char-quads",
                "mupdf-trace-rectangles",
                "mupdf-trace-writing-lines",
                "pdfinfo-page-geometry",
            ],
            "coordinateSpace": "page-display-points-top-left",
            "rotationTransform": ROTATION_TRANSFORM,
            "generatedWithoutNetwork": True,
            "sourceBinding": {
                "kind": "exact-source-pdf-sha256",
                "sourcePdfSha256": sha256,
                "sourcePdfLocalPath": entry["localPath"],
                "acroFormFieldCount": len(fields_payload),
                "paperFieldCount": len(fields),
                "bindingNote": (
                    "This GT is valid only for the exact source PDF edition above. "
                    "Applying it to another sha256 requires a documented "
                    "correspondence entry; filename, template lineage or family "
                    "similarity is not sufficient."
                ),
                "correspondence": [],
            },
            "determinismScope": {
                "host": f"{platform.system()} {platform.machine()}",
                "pythonVersion": platform.python_version(),
                "toolVersions": versions,
                "byteIdenticalRuns": 2,
                "note": (
                    "Byte determinism is verified only on this host with these "
                    "tool versions; sorted keys, fixed rounding and no timestamps "
                    "remove run-to-run variance. Other hosts or tool versions are "
                    "not claimed."
                ),
            },
        },
        "counts": {
            "widgetCount": len(widgets),
            "paperFieldCount": len(fields),
            "labelRequired": len(fields),
            "labelAssigned": label_assigned,
            "labelAmbiguous": ambiguous_count,
            "labelVerification": label_verification_counts,
            "verification": verification_counts,
            "types": dict(sorted(type_counts.items())),
            "excluded": excluded_counts,
            "byPage": by_page,
        },
        "pages": pages,
        "fields": fields,
        "excludedWidgets": sorted(excluded, key=lambda item: (item["pageIndex"], item["object"])),
        "metricsCompatibility": {
            "rect": "tools/corpus/manifest.schema.json#/$defs/rect (xPt,yPt,widthPt,heightPt, display points, top-left)",
            "fieldCore": "id,type,pageIndex,rect,label,labelRequired,labelVerification map directly onto tools/metrics field GT fields",
            "typeExtension": "radio,choice are extra types; pushbutton widgets are excluded, never fields",
            "labelRequiredMeaning": "true for every accepted paper field; labelVerification=none marks a missing/unproven label instead of guessing, independent of the widget-geometry verification",
            "excludedWidgetPolicy": "non-paper widgets are listed in excludedWidgets with a reason and are never scored",
        },
    }
    validate_document(document)
    return document


def validate_document(document: dict[str, Any]) -> None:
    """Fail-closed structural validation mirroring ``gt_schema.json``."""

    def require(condition: bool, message: str) -> None:
        if not condition:
            raise ExtractionError(f"ground truth schema violation: {message}")

    require(document.get("schemaVersion") == SCHEMA_VERSION, "schemaVersion")
    require(document.get("kind") == KIND, "kind")
    for key in ("form", "source", "counts", "pages", "fields", "excludedWidgets"):
        require(key in document, f"missing {key}")
    form = document["form"]
    for key in (
        "id",
        "family",
        "split",
        "title",
        "sha256",
        "pageCount",
        "pageSize",
        "rotation",
        "holdoutSealed",
        "corpusVersion",
        "manifestSchemaVersion",
        "localPath",
    ):
        require(key in form, f"form.{key}")
    require(re.fullmatch(r"[0-9a-f]{64}", form["sha256"]) is not None, "form.sha256")
    require(form["split"] in ("development", "validation", "holdout"), "form.split")
    require(form.get("containsPersonalData") is False, "form.containsPersonalData")
    require(len(document["pages"]) == form["pageCount"], "page count")
    source = document["source"]
    for key in (
        "extractor",
        "extractorVersion",
        "tools",
        "evidence",
        "coordinateSpace",
        "rotationTransform",
        "generatedWithoutNetwork",
        "sourceBinding",
        "determinismScope",
    ):
        require(key in source, f"source.{key}")
    binding = source["sourceBinding"]
    for key in (
        "kind",
        "sourcePdfSha256",
        "sourcePdfLocalPath",
        "acroFormFieldCount",
        "paperFieldCount",
        "bindingNote",
        "correspondence",
    ):
        require(key in binding, f"source.sourceBinding.{key}")
    require(
        binding["kind"] == "exact-source-pdf-sha256", "sourceBinding.kind"
    )
    require(
        binding["sourcePdfSha256"] == form["sha256"],
        "sourceBinding.sourcePdfSha256 must equal form.sha256",
    )
    require(
        re.fullmatch(r"[0-9a-f]{64}", binding["sourcePdfSha256"]) is not None,
        "sourceBinding.sourcePdfSha256",
    )
    require(
        isinstance(binding["acroFormFieldCount"], int)
        and binding["acroFormFieldCount"] >= 0,
        "sourceBinding.acroFormFieldCount",
    )
    require(
        binding["paperFieldCount"] == len(document["fields"]),
        "sourceBinding.paperFieldCount",
    )
    require(isinstance(binding["bindingNote"], str) and binding["bindingNote"].strip(), "sourceBinding.bindingNote")
    require(isinstance(binding["correspondence"], list), "sourceBinding.correspondence")
    for correspondence in binding["correspondence"]:
        require(
            re.fullmatch(r"[0-9a-f]{64}", str(correspondence.get("sha256", ""))) is not None,
            "sourceBinding.correspondence.sha256",
        )
        require(
            isinstance(correspondence.get("note"), str)
            and correspondence["note"].strip(),
            "sourceBinding.correspondence.note",
        )
    determinism = source["determinismScope"]
    for key in ("host", "pythonVersion", "toolVersions", "byteIdenticalRuns", "note"):
        require(key in determinism, f"determinismScope.{key}")
    require(
        isinstance(determinism["byteIdenticalRuns"], int)
        and determinism["byteIdenticalRuns"] >= 1,
        "determinismScope.byteIdenticalRuns",
    )
    for page in document["pages"]:
        for key in ("index", "widthPt", "heightPt", "rotation"):
            require(key in page, f"pages[].{key}")
        require(page["rotation"] in (0, 90, 180, 270), "page rotation")
    counts = document["counts"]
    require(counts["paperFieldCount"] == len(document["fields"]), "paperFieldCount")
    require(counts["labelRequired"] == len(document["fields"]), "labelRequired")
    require(
        sum(counts["verification"].values()) == len(document["fields"]),
        "verification counts",
    )
    require(
        set(counts["labelVerification"]) == set(LABEL_VERIFICATION),
        "labelVerification keys",
    )
    require(
        sum(counts["labelVerification"].values()) == len(document["fields"]),
        "labelVerification counts",
    )
    for reason in (
        "pushbutton",
        "hidden",
        "screen-only",
        "zero-size",
        "calculation-helper",
        "out-of-page",
    ):
        require(reason in counts["excluded"], f"excluded count {reason}")
    seen_rects = set()
    seen_ids = set()
    for field in document["fields"]:
        for key in (
            "id",
            "type",
            "fieldName",
            "pageIndex",
            "rect",
            "labelRequired",
            "labelRequiredBasis",
            "label",
            "labels",
            "labelAmbiguous",
            "labelVerification",
            "group",
            "source",
            "verification",
            "vectorEvidence",
            "notes",
        ):
            require(key in field, f"field.{key}")
        require(field["id"] not in seen_ids, f"duplicate field id {field['id']}")
        seen_ids.add(field["id"])
        require(field["type"] in (
            "text", "number", "date", "multiline", "checkbox", "radio", "choice", "signature"
        ), "field type")
        require(field["verification"] in counts["verification"], "field verification")
        require(
            field["labelVerification"] in LABEL_VERIFICATION,
            "field.labelVerification",
        )
        if field["label"] is None:
            require(
                field["labelVerification"] == "none",
                "null label requires labelVerification none",
            )
        else:
            require(
                field["labelVerification"]
                == ("ambiguous" if field["labelAmbiguous"] else "text-confirmed"),
                "labelVerification must mirror label/labelAmbiguous",
            )
        require(field["labelRequired"] is True, "field.labelRequired")
        require(0 <= field["pageIndex"] < form["pageCount"], "field.pageIndex")
        rect = field["rect"]
        require(rect["widthPt"] >= 0.5 and rect["heightPt"] >= 0.5, "field rect size")
        page = document["pages"][field["pageIndex"]]
        require(
            rect["xPt"] >= -PAGE_BOUND_TOLERANCE
            and rect["yPt"] >= -PAGE_BOUND_TOLERANCE
            and rect["xPt"] + rect["widthPt"]
            <= page["widthPt"] + PAGE_BOUND_TOLERANCE
            and rect["yPt"] + rect["heightPt"]
            <= page["heightPt"] + PAGE_BOUND_TOLERANCE,
            f"field rect outside page {field['id']}",
        )
        key = (
            field["pageIndex"],
            round(rect["xPt"], 2),
            round(rect["yPt"], 2),
            round(rect["widthPt"], 2),
            round(rect["heightPt"], 2),
        )
        require(key not in seen_rects, f"duplicate field rectangle {key}")
        seen_rects.add(key)
        require(len(field["labels"]) <= MAX_LABEL_CANDIDATES, "label candidate cap")
        if field["label"] is not None:
            require(isinstance(field["label"], str) and field["label"].strip(), "label text")
        if field["verification"] == "widget-rect+vector-confirmed":
            require(field["vectorEvidence"] is not None, "vector-confirmed evidence")
        if field["verification"] == "widget-rect+text-confirmed":
            require(field["label"] is not None, "text-confirmed label")
        for candidate in field["labels"]:
            require(candidate["relation"] in (
                "left", "above", "below", "right", "inside", "group-header"
            ), "label relation")
            require(len(candidate["spans"]) >= 1, "label spans")
    for item in document["excludedWidgets"]:
        require(item["excludeReason"] in (
            "pushbutton",
            "hidden",
            "screen-only",
            "zero-size",
            "calculation-helper",
            "out-of-page",
        ), "exclude reason")


# --------------------------------------------------------------------------
# Artifact manifest and CLI
# --------------------------------------------------------------------------

SPLIT_PATH_EXCEPTIONS = {
    ("wohngeld-bayern-mietzuschuss", "wohngeld"): (
        "the Wohngeld reference fixture is stored in its own top-level lane and "
        "its corpus split is validation"
    )
}


def _artifact_directory(document: dict[str, Any]) -> str:
    """Return the directory the document must be stored under.

    The directory is the form split. The single documented exception is the
    Wohngeld reference lane, which is kept separate from the sample splits.
    """
    return document["form"]["split"]


def _validate_artifact_path(document: dict[str, Any], relative: str) -> None:
    first = relative.split("/", 1)[0]
    expected = _artifact_directory(document)
    if first == expected:
        return
    if (document["form"]["id"], first) in SPLIT_PATH_EXCEPTIONS:
        return
    raise ExtractionError(
        f"artifact path {relative} does not match form.split={expected} for "
        f"{document['form']['id']}"
    )


def build_artifact_manifest(root: Path) -> dict[str, Any]:
    forms = []
    for path in sorted(root.glob("*/*.json")):
        if path.name == "manifest.json":
            continue
        document = json.loads(path.read_text(encoding="utf-8"))
        validate_document(document)
        relative = path.relative_to(root).as_posix()
        _validate_artifact_path(document, relative)
        forms.append(
            {
                "id": document["form"]["id"],
                "family": document["form"]["family"],
                "split": document["form"]["split"],
                "path": relative,
                "sha256": document["form"]["sha256"],
                "pageCount": document["form"]["pageCount"],
                "counts": document["counts"],
            }
        )
    total = {
        "forms": len(forms),
        "fields": sum(item["counts"]["paperFieldCount"] for item in forms),
        "labelAssigned": sum(item["counts"]["labelAssigned"] for item in forms),
        "bySplit": {},
        "verification": {
            "widget-rect+vector-confirmed": 0,
            "widget-rect+text-confirmed": 0,
            "vector-only": 0,
            "unverified": 0,
        },
        "labelVerification": {"none": 0, "text-confirmed": 0, "ambiguous": 0},
    }
    for form in forms:
        split = form["split"]
        total["bySplit"][split] = total["bySplit"].get(split, 0) + 1
        for key, value in form["counts"]["verification"].items():
            total["verification"][key] += value
        for key, value in form["counts"]["labelVerification"].items():
            total["labelVerification"][key] += value
    return {
        "schemaVersion": ARTIFACT_MANIFEST_VERSION,
        "kind": "fex-de-gt-artifact-manifest",
        "extractorVersion": EXTRACTOR_VERSION,
        "coordinateSpace": "page-display-points-top-left",
        "containsPersonalData": False,
        "splitPathPolicy": (
            "each document must live under a directory equal to form.split; the "
            "only exception is the Wohngeld reference lane wohngeld/ for "
            "wohngeld-bayern-mietzuschuss"
        ),
        "forms": forms,
        "totals": total,
    }


def dump(document: dict[str, Any]) -> bytes:
    return (json.dumps(document, indent=2, ensure_ascii=False, sort_keys=True) + "\n").encode("utf-8")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", type=Path)
    parser.add_argument("--manifest", type=Path, default=Path("tools/corpus/fex-de/manifest.json"))
    parser.add_argument("--out", type=Path)
    parser.add_argument("--sealed", action="store_true")
    parser.add_argument("--artifact-root", type=Path)
    options = parser.parse_args(argv)
    try:
        if options.pdf is None or options.out is None:
            if options.artifact_root is None:
                parser.error("--pdf and --out are required unless --artifact-root is given")
        if options.pdf is not None and options.out is not None:
            document = extract_document(options.pdf, options.manifest, sealed=options.sealed)
            options.out.parent.mkdir(parents=True, exist_ok=True)
            options.out.write_bytes(dump(document))
            counts = document["counts"]
            if options.sealed or document["form"]["holdoutSealed"]:
                print(
                    f"sealed {document['form']['id']}: pages={document['form']['pageCount']} "
                    f"fields={counts['paperFieldCount']} "
                    f"verification={counts['verification']}"
                )
            else:
                print(
                    f"wrote {options.out} id={document['form']['id']} "
                    f"widgets={counts['widgetCount']} fields={counts['paperFieldCount']} "
                    f"labelAssigned={counts['labelAssigned']} "
                    f"ambiguous={counts['labelAmbiguous']} "
                    f"verification={counts['verification']} excluded={counts['excluded']}"
                )
        if options.artifact_root is not None:
            manifest = build_artifact_manifest(options.artifact_root)
            path = options.artifact_root / "manifest.json"
            path.write_bytes(dump(manifest))
            print(f"wrote {path} forms={manifest['totals']['forms']} fields={manifest['totals']['fields']}")
    except ToolUnavailable as error:
        print(f"UNAVAILABLE: {error}", file=sys.stderr)
        return 2
    except (ExtractionError, OSError, json.JSONDecodeError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
