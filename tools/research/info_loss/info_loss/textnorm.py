"""Deterministic text normalisation and error metrics for the lab.

The normaliser is deliberately aggressive enough to compare OCR of German
print without a German language model (umlaut folding, case folding,
punctuation removal) while remaining one fixed function shared by every
variant. Raw strings are kept alongside so a report can say whether a
difference is a real missing word or only an umlaut/OCR spelling difference.
"""
from __future__ import annotations

import re
import unicodedata
from collections import Counter
from typing import Iterable, Sequence

from rapidfuzz.distance import Levenshtein


def fold_text(text: str) -> str:
    """Lowercase, fold German umlauts, remove punctuation, collapse spaces."""
    value = unicodedata.normalize("NFKC", text).lower()
    value = value.replace("ß", "ss")
    value = value.replace("ä", "ae").replace("ö", "oe").replace("ü", "ue")
    value = re.sub(r"[^a-z0-9]+", " ", value)
    return re.sub(r"\s+", " ", value).strip()


def fold_words(words: Iterable[str]) -> list[str]:
    return [folded for word in words if (folded := fold_text(word))]


def levenshtein(first: str, second: str) -> int:
    """Edit distance with insert/delete/substitute cost 1.

    Rapidfuzz is used because whole-page CER compares strings of several
    thousand characters; the pure-Python dynamic program is quadratic in
    Python and dominates the experiment runtime.
    """
    return int(Levenshtein.distance(first, second))

def cer(reference: str, hypothesis: str) -> float:
    """Character error rate on already-normalised strings."""
    if not reference:
        return 0.0 if not hypothesis else 1.0
    return levenshtein(reference, hypothesis) / len(reference)


def character_recall(reference: str, hypothesis: str) -> float:
    """1 - CER, clipped to 0..1; a diagnostic, not a probability."""
    return max(0.0, min(1.0, 1.0 - cer(reference, hypothesis)))


def exact_word_recall(reference_words: Sequence[str], hypothesis_words: Sequence[str]) -> float:
    if not reference_words:
        return 1.0
    ref = Counter(reference_words)
    hyp = Counter(hypothesis_words)
    matched = sum(min(count, hyp.get(word, 0)) for word, count in ref.items())
    return matched / len(reference_words)


def fuzzy_word_recall(
    reference_words: Sequence[str],
    hypothesis_words: Sequence[str],
    *,
    max_distance_fraction: float = 0.25,
) -> tuple[float, int]:
    """Exact matches plus a greedy one-to-one fuzzy match of the remainder.

    Returns (recall, fuzzy_match_count). A reference word is matched at most
    once, so a repeated OCR word cannot inflate the score.
    """
    if not reference_words:
        return 1.0, 0
    ref = Counter(reference_words)
    hyp = Counter(hypothesis_words)
    exact = sum(min(count, hyp.get(word, 0)) for word, count in ref.items())
    unmatched_ref = list((ref - hyp).elements())
    unmatched_hyp = list((hyp - ref).elements())
    fuzzy = 0
    for reference in sorted(unmatched_ref, key=len, reverse=True):
        best_index: int | None = None
        best_distance = len(reference) + 1
        for index, candidate in enumerate(unmatched_hyp):
            distance = levenshtein(reference, candidate)
            if distance < best_distance:
                best_distance = distance
                best_index = index
        if best_index is not None and best_distance / max(1, len(reference)) <= max_distance_fraction:
            fuzzy += 1
            unmatched_hyp.pop(best_index)
    return (exact + fuzzy) / len(reference_words), fuzzy


def join_words(words: Iterable[str]) -> str:
    return " ".join(word for word in words if word)
