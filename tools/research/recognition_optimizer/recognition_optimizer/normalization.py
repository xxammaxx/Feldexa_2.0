"""The official FEX-DE label normalizer, pinned for every benchmark.

This is a direct reference implementation of ``_normalizeLabel`` in
``tools/metrics/field_metrics.dart``. Benchmark-B must use this function and
the same claim semantics as variant A; the assignment lab's richer
``canonical_text`` is a separate diagnostic and never a headline metric.
"""
from __future__ import annotations

import unicodedata


def whitespace(value: str) -> str:
    return " ".join(value.split())


def normalize_label(value: str) -> str:
    """Dart ``_normalizeLabel``: collapse, lowercase, fold umlauts, keep L/N."""
    text = whitespace(value).lower()
    for source, target in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        text = text.replace(source, target)
    out: list[str] = []
    pending_space = False
    for char in text:
        category = unicodedata.category(char)
        if category.startswith("L") or category.startswith("N"):
            if pending_space and out:
                out.append(" ")
            pending_space = False
            out.append(char)
        else:
            pending_space = True
    return "".join(out).strip()


def normalized_equal(left: str, right: str) -> bool:
    return normalize_label(left) == normalize_label(right)
