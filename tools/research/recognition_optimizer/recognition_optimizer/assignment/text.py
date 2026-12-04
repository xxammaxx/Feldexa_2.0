"""Deterministic text canonicalisation and label-shape features.

Canonicalisation is used only for comparison and for text-shape evidence. It
never changes the raw evidence that is emitted in assignments.
"""
from __future__ import annotations

import re
import unicodedata

_SOFT_HYPHEN = "\u00ad"
_SOFT_HYPHEN_BREAK = re.compile("\u00ad\\s*")
_HYPHEN_BREAK = re.compile(r"[-\u2010\u2011\u2012\u2013\u2014]\s+")
_SPACES = re.compile(r"[\s\u00a0]+")
_PUNCT = re.compile(r"[^0-9a-z]+")
_DATE = re.compile(r"^\d{1,2}[.\-/]\d{1,2}[.\-/]\d{2,4}$")
_NUMBER = re.compile(r"^[\d\s.,:/-]+$")
_CURRENCY = re.compile(r"^[\d\s.,]+(?:euro|eur|€)$")
_MASK = re.compile(r"^(?:[a-z]{0,4}[.\-/]){1,4}[a-z]{0,4}$")


def canonical_text(text: str | None) -> str:
    """Canonical comparison form of a label or caption.

    NFKC, soft hyphens removed, words broken across lines rejoined, German
    umlauts folded, case folded and punctuation collapsed to single spaces.
    """
    if not text:
        return ""
    value = unicodedata.normalize("NFKC", text)
    value = _SOFT_HYPHEN_BREAK.sub("", value)
    value = _HYPHEN_BREAK.sub("", value)
    value = (
        value.replace("\u00df", "ss")
        .replace("\u00e4", "ae")
        .replace("\u00f6", "oe")
        .replace("\u00fc", "ue")
        .replace("\u00c4", "Ae")
        .replace("\u00d6", "Oe")
        .replace("\u00dc", "Ue")
    )
    value = _SPACES.sub(" ", value).strip().casefold()
    value = _PUNCT.sub(" ", value)
    return _SPACES.sub(" ", value).strip()


def display_text(spans: list[str]) -> str:
    """Join caption spans for display; hyphenated breaks are re-joined."""
    if not spans:
        return ""
    parts = [spans[0].strip()]
    for span in spans[1:]:
        previous = parts[-1]
        current = span.strip()
        if previous.endswith(_SOFT_HYPHEN):
            parts[-1] = previous[:-1] + current
        elif previous.endswith(("-", "\u2010", "\u2011")) and current[:1].islower():
            parts[-1] = previous[:-1] + current
        else:
            parts.append(current)
    return "\n".join(parts)


def has_letters(text: str) -> bool:
    return sum(1 for char in text if char.isalpha()) >= 2


def word_count(text: str) -> int:
    return len([part for part in _SPACES.split(text.strip()) if part])


def is_value_like(text: str) -> bool:
    """True for printed values/masks that are unlikely to name a field."""
    value = text.strip()
    if not value:
        return True
    folded = canonical_text(value)
    if not folded:
        return True
    if _DATE.match(value.replace(" ", "")):
        return True
    if _NUMBER.match(value) and sum(char.isdigit() for char in value) >= 2:
        return True
    if _CURRENCY.match(folded.replace(" ", "")):
        return True
    mask = value.casefold().replace(" ", "")
    if _MASK.match(mask) and (
        any(char.isdigit() for char in value)
        or sum(mask.count(separator) for separator in ".-/") >= 2
    ):
        return True
    return False


def is_heading_like(text: str) -> bool:
    """Short, noun-phrase-like line that can head a whole group of fields."""
    stripped = text.strip()
    if not has_letters(stripped):
        return False
    if word_count(stripped) > 5 or len(stripped) > 70:
        return False
    return not stripped.endswith((".", ";"))


def ends_with_label_punctuation(text: str) -> bool:
    return text.rstrip().endswith((":", ")"))
