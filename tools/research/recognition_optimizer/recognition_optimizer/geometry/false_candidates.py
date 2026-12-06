"""Detector-level printed-graphic filter (research lab).

A blank form contains printed symbols, pictograms, character counters, margin
marks, rotated stamps, headers/footers and decorative rules that can look like
small fillable whitespace. The production detector already rejects most of
them, but a printed glyph whose counter is a narrow white region can survive
as a tall text candidate.

The rule below is the lab reference for the Dart detector port. It uses only
measured component evidence (kind, aspect, fill, interior ink, area and surface
provenance), never a Unicode code point, a page position, a form id or a
fixture constant. A real empty field is almost purely white; a printed glyph
counter carries printed ink and is taller than wide. Checkbox-shaped components
and native PDF fields are never filtered. Table cells and caption bands are
preserved because a framed writing area can carry a printed mask.
"""
from __future__ import annotations

from dataclasses import dataclass

# Calibrated norms, not fixture constants. Measured on the T403 production
# detector inventory and checked against the Bafoeg/Buergergeld AcroForm
# widgets: every genuine non-checkbox field is wider than tall (min aspect
# 1.83), while the printed symbol candidates are 0.32-0.40.
MAX_ASPECT = 0.90
MAX_FILL_RATIO = 0.99
MIN_INK_FRACTION = 0.02
MAX_AREA_PT2 = 3000.0

FRAMED_SURFACES = frozenset({"gridCell", "bottomCaption", "native"})


@dataclass(frozen=True)
class CandidateEvidence:
    """The detector evidence the filter may use."""

    kind: str  # "text" | "checkbox"
    width_pt: float
    height_pt: float
    fill_ratio: float
    ink_fraction: float
    surface: str = "hole"
    evidence: str = "structural"


def is_printed_graphic(candidate: CandidateEvidence) -> bool:
    """True when a non-checkbox component is printed matter, not a field."""
    if candidate.kind == "checkbox":
        return False
    if candidate.evidence == "native":
        return False
    if candidate.surface in FRAMED_SURFACES:
        return False
    if candidate.height_pt <= 0 or candidate.width_pt <= 0:
        return False
    aspect = candidate.width_pt / candidate.height_pt
    area = candidate.width_pt * candidate.height_pt
    return (
        aspect < MAX_ASPECT
        and candidate.fill_ratio < MAX_FILL_RATIO
        and candidate.ink_fraction > MIN_INK_FRACTION
        and area < MAX_AREA_PT2
    )
