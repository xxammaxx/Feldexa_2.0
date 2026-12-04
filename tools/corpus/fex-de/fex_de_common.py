"""Shared constants, AcroForm classification and text-layer scanning for FEX-DE.

The text-layer scanner is deliberately heuristic: it looks for structured
personal-data patterns (e-mail, IBAN, phone, street address, label-adjacent
person names) and classifies a match as ``personal-data`` unless its immediate
context is an official authority contact block or a fictional ``Muster``
example. The ±2-line context is deliberately broad: a real personal contact
printed near an authority letterhead or a ``Muster*`` example is not fatal, and
the label list covers only common field labels. It cannot prove the absence of
free-form applicant names; every manifest entry records the scan method, match
counts and categories so the evidence is reproducible instead of asserted.
Replay assumes the same poppler ``pdftotext`` text extraction; the verifier
fails closed on any count/category drift.
"""

from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

SPLITS = ("development", "validation", "holdout")
ALLOWED_VALUE_KINDS = frozenset(
    {"calculated-zero", "date-default", "checkbox-default"}
)

# Evidence is replayable only with a compatible poppler pdftotext extraction;
# the verifier rejects any count/category drift rather than guessing.
TEXT_SCAN_METHOD = "pdftotext-utf8-regex-v1"

_PERSONAL = "personal-data"
_OFFICIAL = "official-contact"
_FICTIONAL = "fictional-example"

# Context windows are +/-2 lines: official letterheads span a publisher line,
# a unit line and an address/e-mail line, while a filled applicant field is not
# normally surrounded by authority wording.
_CONTEXT_LINES = 2
_AUTHORITY_MARKERS = (
    "landeshauptstadt",
    "sozialreferat",
    "amt für",
    "behörde",
    "behördlicher",
    "datenschutzbeauftragter",
    "ministerium",
    "senat",
    "gericht",
    "justiz",
    "finanzamt",
    "agentur für arbeit",
    "stadtverwaltung",
    "gemeinde",
    "landratsamt",
    "bezirksamt",
    "universität",
    "hochschule",
    "bundesamt",
    "impressum",
)
_FICTIONAL_MARKER = re.compile(
    r"\bMuster(?:stadt|mann|frau|hausen|straße|str|weg|platz|gasse|ring|"
    r"allee|name|vorname|firma|bescheid)\b",
    re.IGNORECASE,
)
_GENERIC_MAILBOXES = frozenset(
    {
        "buergerservice",
        "datenschutz",
        "info",
        "kontakt",
        "post",
        "poststelle",
        "presse",
        "service",
        "soz",
        "verwaltung",
    }
)

_EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
_IBAN = re.compile(r"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]){10,30}\b")
_PHONE = re.compile(
    r"(?<![\w+])(?:\+49[\s-]?|0)[1-9]\d{1,4}"
    r"(?:[\s-]\(?\d{2,8}\)?){1,3}(?!\d)"
)
_STREET = re.compile(
    r"\b(?:[A-ZÄÖÜ][a-zäöüßA-ZÄÖÜ.-]*(?:straße|str\.|weg|platz|allee|"
    r"gasse|ring|damm)|St\.-[A-Za-zÄÖÜäöüß-]+-Str\.)\s+\d+[A-Za-z]?\b"
)
_PERSON_WITH_TITLE = re.compile(
    r"\b(?:Herrn?|Frau)\s+[A-ZÄÖÜ][a-zäöüß-]+"
    r"(?:\s+[A-ZÄÖÜ][a-zäöüß-]+)?"
)
_PERSON_AFTER_LABEL = re.compile(
    r"\b(?:Name|Vorname|Familienname|Geburtsname|Ansprechpartner(?:in)?)"
    r"\s*[:\-]\s*[A-ZÄÖÜ][a-zäöüß-]+(?:\s+[A-ZÄÖÜ][a-zäöüß-]+)+"
)

_PATTERNS = (
    ("email", _EMAIL),
    ("iban", _IBAN),
    ("phone", _PHONE),
    ("address", _STREET),
    ("person-name", _PERSON_WITH_TITLE),
    ("person-name", _PERSON_AFTER_LABEL),
)


class CalculationProbeError(Exception):
    """qpdf could not be used to inspect an AcroForm calculation action."""


@dataclass(frozen=True)
class TextFinding:
    """One scanner hit. Raw matched text is intentionally not retained."""

    category: str
    classification: str
    line: int


def strip_unicode_prefix(value: Any) -> str:
    """Return a PDF text value without qpdf's ``u:`` UTF-16 marker."""
    text = "" if value is None else str(value)
    if text.startswith("u:"):
        text = text[2:]
    return text.strip()


def is_numeric_zero(value: Any) -> bool:
    """True when a stripped AcroForm value parses as the number zero."""
    try:
        return float(strip_unicode_prefix(value)) == 0.0
    except (TypeError, ValueError):
        return False


def classify_field_value(
    field: dict[str, Any],
    *,
    calculated_zero_verified: bool = False,
) -> str | None:
    """Classify one qpdf AcroForm field value.

    ``None`` means the field is empty. The only non-empty values accepted for a
    blank official form are form defaults: an unchecked-style ``/Off`` is empty,
    a ``/Yes`` checkbox is accepted only when it is the document default, a
    numeric zero is a calculated sum only when the caller verified its
    ``/AA /C`` calculation action, and a date is accepted only when it is the
    document default placeholder. Anything else is ``"other"`` (or
    ``"unconfirmed-zero"`` for a zero without a verified calculation action)
    and must fail a blank-form check instead of being silently ignored.
    """
    value = strip_unicode_prefix(field.get("value"))
    if value in ("", "/Off"):
        return None
    default = strip_unicode_prefix(field.get("defaultvalue"))
    if value == "/Yes":
        return "checkbox-default" if default == "/Yes" else "other"
    if is_numeric_zero(value):
        return "calculated-zero" if calculated_zero_verified else "unconfirmed-zero"
    try:
        float(value)
    except ValueError:
        pass
    else:
        return "other"
    if re.fullmatch(r"\d{1,2}\.\d{1,2}\.\d{4}", value) and default == value:
        return "date-default"
    return "other"


def _classification(category: str, window: str, match_text: str) -> str:
    # Bounded heuristic: any authority marker in the +/-2-line window makes an
    # e-mail/phone/address official-contact, and any Muster* marker makes every
    # hit fictional. A personal contact printed inside an authority letterhead
    # (or near a Muster example) is therefore not fatal. This is intentional
    # corpus hygiene, not a semantic guarantee; the evidence keeps the context
    # counts inspectable and filled AcroForm values are rejected separately.
    if category == "fictional-marker":
        return _FICTIONAL
    if _FICTIONAL_MARKER.search(window):
        return _FICTIONAL
    if category in {"email", "phone", "address"}:
        if any(marker in window for marker in _AUTHORITY_MARKERS):
            return _OFFICIAL
        if category == "email":
            local_part = match_text.split("@", 1)[0].lower()
            if local_part in _GENERIC_MAILBOXES:
                return _OFFICIAL
    return _PERSONAL


def scan_text_personal_data(text: str) -> list[TextFinding]:
    """Scan extracted text for personal-data-like patterns.

    Context classification:
    * ``fictional-example`` when a ``Muster*`` marker is within the window;
    * ``official-contact`` for e-mail/phone/address matches inside an authority
      letterhead block or for generic role mailboxes;
    * ``personal-data`` otherwise, including every detected person name.

    Findings are deduplicated by (category, line, classification).
    """
    lines = text.splitlines()
    findings: list[TextFinding] = []
    seen: set[tuple[str, int, str]] = set()

    def add(category: str, line_index: int, match_text: str) -> None:
        start = max(0, line_index - _CONTEXT_LINES)
        end = min(len(lines), line_index + _CONTEXT_LINES + 1)
        window = "\n".join(lines[start:end]).lower()
        classification = _classification(category, window, match_text)
        key = (category, line_index, classification)
        if key not in seen:
            seen.add(key)
            findings.append(TextFinding(category, classification, line_index + 1))

    for index, line in enumerate(lines):
        for category, pattern in _PATTERNS:
            for match in pattern.finditer(line):
                add(category, index, match.group(0))
        for match in _FICTIONAL_MARKER.finditer(line):
            add("fictional-marker", index, match.group(0))
    return findings


def text_layer_evidence(findings: Iterable[TextFinding]) -> dict[str, Any]:
    """Build the deterministic manifest evidence object for a scan."""
    findings = list(findings)
    personal = [item for item in findings if item.classification == _PERSONAL]
    contextual: dict[str, int] = {}
    for item in findings:
        if item.classification == _PERSONAL:
            continue
        contextual[item.classification] = contextual.get(item.classification, 0) + 1
    return {
        "method": TEXT_SCAN_METHOD,
        "personalDataMatches": len(personal),
        "personalDataCategories": sorted({item.category for item in personal}),
        "contextualMatches": dict(sorted(contextual.items())),
    }


_REFERENCE = re.compile(r"^(\d+)\s+\d+\s+R$")


def _comment_stripped(text: str) -> str:
    return re.sub(r"%[^\n]*", "", text)


def _action_from_aa_text(text: str) -> str | None:
    """Return the ``/C`` action text from an additional-actions dictionary."""
    text = _comment_stripped(text)
    inline = re.search(r"/C\s*<<(.*?)>>", text, re.DOTALL)
    if inline:
        return "<<" + inline.group(1) + ">>"
    reference = re.search(r"/C\s+(\d+\s+\d+\s+R)", text)
    return reference.group(1) if reference else None


def _action_from_annotation_text(text: str) -> str | None:
    """Return the ``/AA /C`` action text from a direct ``/AA`` dictionary."""
    text = _comment_stripped(text)
    direct = re.search(r"/AA\s*<<(.*?)>>", text, re.DOTALL)
    return _action_from_aa_text(direct.group(1)) if direct else None


def is_calculate_action(text: str) -> bool:
    """True when an action dictionary calls Acrobat's ``AFSimple_Calculate``."""
    text = _comment_stripped(text)
    return bool(
        re.search(r"/S\s*/JavaScript", text)
        and "AFSimple_Calculate" in text
    )


def _qpdf_show_object(pdf: Path, reference: str, qpdf: str) -> str:
    """Show one PDF object via qpdf.

    qpdf exits 3 after printing a usable object when it repaired a malformed
    stream (the same warning mode accepted elsewhere). Exit 3 is accepted only
    when stdout is non-empty; an empty warning is a probe failure. Other
    non-zero exits always fail closed.
    """
    match = _REFERENCE.match(reference.strip())
    if not match:
        raise CalculationProbeError(f"unsupported object reference {reference!r}")
    completed = subprocess.run(
        [qpdf, f"--show-object={match.group(1)}", str(pdf)],
        capture_output=True,
    )
    stderr = completed.stderr.decode("latin-1", "replace").strip()
    if completed.returncode not in (0, 3) or (
        completed.returncode == 3 and not completed.stdout.strip()
    ):
        raise CalculationProbeError(
            f"qpdf --show-object={match.group(1)} failed on {pdf} "
            f"(exit {completed.returncode}): {stderr[:300]}"
        )
    # Object dictionaries can contain PDFDocEncoding bytes, not UTF-8; the
    # tokens we match (``/AA``, ``/C``, ``/S``, ``AFSimple_Calculate``) are ASCII.
    return completed.stdout.decode("latin-1", errors="replace")


def _field_object_roots(field: dict[str, Any]) -> list[str]:
    """Candidate field/annotation object references, most specific first."""
    roots = []
    for value in (field.get("parent"), field.get("object")):
        if isinstance(value, str) and value.strip():
            roots.append(value)
    annotation = field.get("annotation")
    if isinstance(annotation, dict):
        value = annotation.get("object")
        if isinstance(value, str) and value.strip():
            roots.append(value)
    return list(dict.fromkeys(roots))


def _parent_reference(text: str) -> str | None:
    match = re.search(
        r"/Parent\s+(\d+\s+\d+\s+R)", _comment_stripped(text)
    )
    return match.group(1) if match else None


def field_calculation_action(
    pdf: Path,
    field: dict[str, Any],
    *,
    qpdf: str = "qpdf",
) -> str | None:
    """Return the field's ``/AA /C`` action text.

    The probe starts with qpdf's field ``parent`` object, falls back to the
    field/widget ``object`` and the ``annotation.object``, and walks ``/Parent``
    up to five levels per root. ``None`` means no calculation action was found.
    qpdf failures raise :class:`CalculationProbeError` so a probe error is never
    mistaken for a missing action.
    """
    seen: set[str] = set()
    for root in _field_object_roots(field):
        reference = root
        for _ in range(5):
            if not reference or reference in seen:
                break
            seen.add(reference)
            text = _qpdf_show_object(pdf, reference, qpdf)
            indirect = re.search(
                r"/AA\s+(\d+\s+\d+\s+R)", _comment_stripped(text)
            )
            if indirect:
                action = _action_from_aa_text(
                    _qpdf_show_object(pdf, indirect.group(1), qpdf)
                )
            else:
                action = _action_from_annotation_text(text)
            if action is not None:
                if action.strip().startswith("<<"):
                    return action
                return _qpdf_show_object(pdf, action, qpdf)
            reference = _parent_reference(text)
    return None
