"""Lexicon for deterministic OCR text normalization.

The vocabulary is derived from the existing Feldexa dictionaries and norm
rules; it is parsed from the sources at load time instead of being restated
here:

- ``packages/feldexa_recognition/lib/src/suggestion_schema.dart`` —
  ``keywordLexiconV1`` (the section 3.1 keyword lexicon).
- ``packages/feldexa_recognition/lib/src/keyword_lexicon.dart`` — the
  documented section 3.2 keyword classes.
- ``packages/feldexa_recognition/lib/src/label_observation.dart`` — the closed
  checkbox glyph set, the protected labels and the checkbox option words.
- ``tools/corpus/de-ocr/reference-de.ground-truth.json`` — German authority
  terms and field labels of the synthetic de-ocr reference. Fictional-name
  lines are excluded so the lexicon never encourages rewriting names.

The lexicon only supplies candidates for scoring. A rule may use it to accept
a candidate, never to invent text on its own. It is never derived from the
corpus ground truth under evaluation.
"""
from __future__ import annotations

import json
import re
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Mapping

from rapidfuzz import fuzz, process


class LexiconSourceError(RuntimeError):
    """A required lexicon source is missing or unparseable."""


#: Legitimate option words that start with a checkbox-glyph letter.
#:
#: ``packages/feldexa_recognition/test/label_assignment_norm_test.dart``
#: (``clean clipped options keep a glyph first letter``) pins this list. Such
#: words must never lose their first character to the fused-glyph rule.
GLYPH_PROTECTED_WORDS = frozenset(
    {"immobilien", "divers", "unter", "ohne", "nichteheliche"}
)

_DART_QUOTED = re.compile(r"'((?:\\.|[^'\\])*)'")
_WORD = re.compile(r"[A-Za-zÄÖÜäöüßẞ]{3,}")


def _normalize_word(value: str) -> str:
    """Casefold a token for lexicon lookup; keep inner ``/`` and ``-``."""
    token = value.strip(" .,;:!?()[]{}\"'„“”")
    return unicodedata.normalize("NFC", token).casefold()


def _dart_strings(block: str) -> list[str]:
    out: list[str] = []
    for raw in _DART_QUOTED.findall(block):
        out.append(raw.replace("\\'", "'").replace("\\\\", "\\"))
    return out


def _block(text: str, marker: str, opener: str, closer: str) -> str:
    start = text.find(marker)
    if start < 0:
        raise LexiconSourceError(f"marker not found: {marker}")
    open_at = text.find(opener, start)
    close_at = text.find(closer, open_at + 1)
    if open_at < 0 or close_at < 0:
        raise LexiconSourceError(f"unterminated block for marker: {marker}")
    return text[open_at + 1 : close_at]


@dataclass(frozen=True)
class Lexicon:
    """Closed vocabulary used for controlled candidate scoring."""

    words: frozenset[str] = frozenset()
    options: frozenset[str] = frozenset()
    protected: frozenset[str] = frozenset()
    glyphs: frozenset[str] = frozenset()
    glyph_protected: frozenset[str] = GLYPH_PROTECTED_WORDS
    sources: Mapping[str, int] = field(default_factory=dict)

    @classmethod
    def empty(cls) -> "Lexicon":
        return cls()

    def contains(self, word: str) -> bool:
        normalized = _normalize_word(word)
        return bool(normalized) and normalized in self.words

    def is_option(self, word: str) -> bool:
        normalized = _normalize_word(word)
        if normalized in self.options:
            return True
        stripped = normalized.rstrip(".!?")
        return stripped != normalized and stripped in self.options

    def is_protected(self, word: str) -> bool:
        normalized = _normalize_word(word)
        return normalized in self.protected

    def best_matches(
        self, word: str, *, cutoff: float = 90.0, limit: int = 5
    ) -> list[tuple[str, float]]:
        """Return ``(word, score)`` candidates in deterministic order."""
        query = _normalize_word(word)
        if not query or not self.words:
            return []
        choices = sorted(self.words)
        matches = process.extract(
            query,
            choices,
            scorer=fuzz.ratio,
            score_cutoff=cutoff,
            limit=limit,
        )
        return [(str(match[0]), float(match[1])) for match in matches]


def load_repo_lexicon(repo_root: str | Path) -> Lexicon:
    """Parse the lexicon from the Feldexa sources under ``repo_root``."""
    root = Path(repo_root)
    src = root / "packages/feldexa_recognition/lib/src"
    schema_path = src / "suggestion_schema.dart"
    keyword_path = src / "keyword_lexicon.dart"
    observation_path = src / "label_observation.dart"
    reference_path = root / "tools/corpus/de-ocr/reference-de.ground-truth.json"
    for path in (schema_path, keyword_path, observation_path, reference_path):
        if not path.is_file():
            raise LexiconSourceError(f"lexicon source missing: {path}")

    schema_text = schema_path.read_text(encoding="utf-8")
    keyword_text = keyword_path.read_text(encoding="utf-8")
    observation_text = observation_path.read_text(encoding="utf-8")

    keyword_list_block = _block(
        schema_text, "keywordLexiconV1", "[", "]"
    )
    keyword_list = {_normalize_word(item) for item in _dart_strings(keyword_list_block)}

    keyword_class_block = _block(
        keyword_text, "_keywordClasses", "{", "}"
    )
    keyword_classes = {
        _normalize_word(item) for item in _dart_strings(keyword_class_block)
    }

    glyph_block = _block(observation_text, "_checkboxGlyphs", "{", "}")
    glyphs = frozenset(_dart_strings(glyph_block))

    protected_block = _block(observation_text, "_protectedLabels", "{", "}")
    protected = frozenset(_normalize_word(w) for w in _dart_strings(protected_block))

    option_block = _block(observation_text, "_checkboxOptionWords", "{", "}")
    options = frozenset(_normalize_word(w) for w in _dart_strings(option_block))

    reference = json.loads(reference_path.read_text(encoding="utf-8"))
    reference_words: set[str] = set()
    for line in reference.get("lines", []):
        if line.get("role") == "fictional_name":
            continue
        for token in _WORD.findall(str(line.get("text", ""))):
            reference_words.add(_normalize_word(token))
    for term in reference.get("requiredAuthorityTerms", []):
        for token in _WORD.findall(str(term)):
            reference_words.add(_normalize_word(token))

    words = frozenset(
        w
        for w in (keyword_list | keyword_classes | options | protected | reference_words)
        if w
    )
    sources = {
        "suggestion_schema.keywordLexiconV1": len(keyword_list),
        "keyword_lexicon._keywordClasses": len(keyword_classes),
        "label_observation.options": len(options),
        "label_observation.protected": len(protected),
        "de_ocr.reference_words": len(reference_words),
        "words": len(words),
    }
    return Lexicon(
        words=words,
        options=options,
        protected=protected,
        glyphs=glyphs,
        sources=dict(sorted(sources.items())),
    )


def resolve_repo_root(start: str | Path | None = None) -> Path:
    """Walk up from ``start`` to the first directory with the Dart sources."""
    current = Path(start) if start is not None else Path(__file__)
    if current.is_file():
        current = current.parent
    for candidate in (current, *current.parents):
        if (
            candidate
            / "packages/feldexa_recognition/lib/src/suggestion_schema.dart"
        ).is_file():
            return candidate
    raise LexiconSourceError(
        "could not locate the Feldexa repository root from "
        f"{current}; pass --repo-root explicitly"
    )
