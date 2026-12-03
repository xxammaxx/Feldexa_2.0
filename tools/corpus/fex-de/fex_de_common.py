"""Shared constants and AcroForm-value classification for FEX-DE tooling."""

from __future__ import annotations

import re
from typing import Any

SPLITS = ("development", "validation", "holdout")
ALLOWED_VALUE_KINDS = frozenset(
    {"calculated-zero", "date-default", "checkbox-default"}
)


def strip_unicode_prefix(value: Any) -> str:
    """Return a PDF text value without qpdf's ``u:`` UTF-16 marker."""
    text = "" if value is None else str(value)
    if text.startswith("u:"):
        text = text[2:]
    return text.strip()


def classify_field_value(field: dict[str, Any]) -> str | None:
    """Classify one qpdf AcroForm field value.

    ``None`` means the field is empty. The only non-empty values accepted for a
    blank official form are form defaults: an unchecked-style ``/Off`` is empty,
    a ``/Yes`` checkbox is accepted only when it is the document default, a
    numeric zero is a calculated sum, and a date is accepted only when it is
    the document default placeholder. Anything else is ``"other"`` and must
    fail a blank-form check instead of being silently ignored.
    """
    value = strip_unicode_prefix(field.get("value"))
    if value in ("", "/Off"):
        return None
    default = strip_unicode_prefix(field.get("defaultvalue"))
    if value == "/Yes":
        return "checkbox-default" if default == "/Yes" else "other"
    try:
        number = float(value)
    except ValueError:
        number = None
    if number is not None:
        return "calculated-zero" if number == 0.0 else "other"
    if re.fullmatch(r"\d{1,2}\.\d{1,2}\.\d{4}", value) and default == value:
        return "date-default"
    return "other"
