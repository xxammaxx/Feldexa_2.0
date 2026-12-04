"""Deterministic OCR text normalization with raw-evidence preservation.

Every rule is a pure text transform over one observation. The raw text is
never discarded: each applied rule is recorded as a :class:`RuleHit` carrying
the text before and after the transform, so a consumer can audit every edit.
Rules never rewrite numbers, amounts, dates or personal data; token rules skip
tokens that contain digits or number separators, and fuzzy candidates are only
accepted when they are members of the closed lexicon.

Rule ids (stable):
``mojibake_repair``, ``control_char_remove``, ``zero_width_remove``,
``soft_hyphen_remove``, ``linebreak_hyphen_join``,
``broken_hyphenation_join``, ``nbsp_option_separator``,
``whitespace_collapse``, ``fused_checkbox_glyph``, ``similar_character``,
``broken_umlaut``, ``incomplete_caption_join``, ``incomplete_caption``,
``fused_answer_options``.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass, field
from typing import Any, Mapping

from rapidfuzz import fuzz

from .lexicon import Lexicon


# UTF-8 bytes decoded as Latin-1 (the usual PDF/OCR mojibake).
_MOJIBAKE = (
    ("â€ž", "„"),
    ("â€œ", "“"),
    ("â€™", "’"),
    ("â€“", "–"),
    ("â€”", "—"),
    ("â‚¬", "€"),
    ("Ã¤", "ä"),
    ("Ã¶", "ö"),
    ("Ã¼", "ü"),
    ("ÃŸ", "ß"),
    ("Ã„", "Ä"),
    ("Ã–", "Ö"),
    ("Ãœ", "Ü"),
    ("Â°", "°"),
    ("Â", ""),
)

_GERMAN_LETTER = "A-Za-zÄÖÜäöüßẞ"

#: Every rule id the module can emit, in application order.
ALL_RULE_IDS: tuple[str, ...] = (
    "mojibake_repair",
    "control_char_remove",
    "zero_width_remove",
    "linebreak_hyphen_join",
    "soft_hyphen_remove",
    "broken_hyphenation_join",
    "nbsp_option_separator",
    "whitespace_collapse",
    "fused_checkbox_glyph",
    "fused_option_boundary",
    "similar_character",
    "broken_umlaut",
    "fused_answer_options",
    "incomplete_caption_join",
    "incomplete_caption",
)

#: Determiners, prepositions and conjunctions that cannot end a full caption.
_TRAILING_CONNECTORS = frozenset(
    {
        "der",
        "die",
        "das",
        "des",
        "dem",
        "den",
        "von",
        "vom",
        "zur",
        "zum",
        "im",
        "in",
        "bei",
        "für",
        "und",
        "oder",
        "sowie",
        "mit",
        "aus",
        "auf",
        "an",
        "am",
        "zu",
        "über",
        "als",
        "wie",
        "bzw",
        "bzw.",
    }
)

#: Function words that may follow a separated checkbox glyph.
_FUNCTION_WORDS = frozenset(
    {
        "in",
        "im",
        "aus",
        "für",
        "bei",
        "von",
        "mit",
        "der",
        "die",
        "das",
        "dem",
        "den",
        "zu",
        "zur",
        "zum",
        "am",
        "an",
        "auf",
        "über",
    }
)

#: Character confusions that occur inside alphabetic OCR tokens. The table is
#: deliberately small; every candidate still needs a lexicon match.
_CONFUSIONS: tuple[tuple[str, str], ...] = (
    ("0", "O"),
    ("1", "l"),
    ("5", "S"),
    ("8", "B"),
    ("|", "l"),
    ("I", "l"),
    ("l", "I"),
    ("rn", "m"),
    ("vv", "w"),
    ("cl", "d"),
)

#: Gender suffixes that turn ``Wort/in`` or ``Wort/r`` into a valid option.
_SLASH_SUFFIXES = frozenset({"in", "r", "n", "innen", "e", "er"})

#: Closed answer options that may be fused on one OCR line. Longer option
#: phrases (``aus sonstigen Gründen``, ``häuslich pflegebedürftig``) are not
#: split at the text level; their boundary needs the option-zone geometry.
_ATOMIC_OPTIONS = frozenset(
    {
        "ja",
        "nein",
        "divers",
        "weiblich",
        "männlich",
        "maennlich",
        "ledig",
        "verheiratet",
        "geschieden",
        "verwitwet",
        "getrennt",
        "k.a.",
        "ka",
        "keine",
    }
)

_GUARDED_FIELD_TYPES = frozenset({"number", "date", "checkbox", "signature"})


@dataclass(frozen=True)
class RuleHit:
    """One applied rule with its evidence."""

    rule_id: str
    before: str
    after: str
    evidence: Mapping[str, Any] = field(default_factory=dict)

    @property
    def changed(self) -> bool:
        return self.before != self.after

    def to_dict(self) -> dict[str, Any]:
        return {
            "ruleId": self.rule_id,
            "before": self.before,
            "after": self.after,
            "changed": self.changed,
            "evidence": dict(self.evidence),
        }


@dataclass(frozen=True)
class TextObservation:
    """One OCR text observation plus optional label context."""

    text: str
    field_type: str | None = None
    is_label: bool = True
    next_line: str | None = None


@dataclass(frozen=True)
class NormalizationResult:
    raw_text: str
    normalized_text: str
    hits: tuple[RuleHit, ...] = ()

    @property
    def changed(self) -> bool:
        return self.normalized_text != self.raw_text

    @property
    def rule_ids(self) -> tuple[str, ...]:
        seen: list[str] = []
        for hit in self.hits:
            if hit.rule_id not in seen:
                seen.append(hit.rule_id)
        return tuple(seen)

    @property
    def detection_only_rule_ids(self) -> tuple[str, ...]:
        ids: list[str] = []
        for hit in self.hits:
            if not hit.changed and hit.rule_id not in ids:
                ids.append(hit.rule_id)
        return tuple(ids)

    def to_dict(self) -> dict[str, Any]:
        return {
            "rawText": self.raw_text,
            "normalizedText": self.normalized_text,
            "changed": self.changed,
            "ruleIds": list(self.rule_ids),
            "detectionOnlyRuleIds": list(self.detection_only_rule_ids),
            "hits": [hit.to_dict() for hit in self.hits],
        }


def fold_for_comparison(text: str | None) -> str:
    """Mirror ``tools/metrics/field_metrics.dart`` ``_normalizeLabel``.

    Used only to compare labels; never written back to the observation.
    """
    if not text:
        return ""
    value = re.sub(r"\s+", " ", text, flags=re.UNICODE).strip().lower()
    value = (
        value.replace("ä", "ae")
        .replace("ö", "oe")
        .replace("ü", "ue")
        .replace("ß", "ss")
    )
    kept = [
        ch if unicodedata.category(ch)[0] in ("L", "N") else " "
        for ch in value
    ]
    return re.sub(r"\s+", " ", "".join(kept), flags=re.UNICODE).strip()


def _core(token: str) -> str:
    return token.strip(" .,;:!?()[]{}\"'„“”")


def _has_letter(token: str) -> bool:
    return any(ch.isalpha() for ch in token)


def _has_digit(token: str) -> bool:
    return any(ch.isdigit() for ch in token)


def _is_numeric_like(token: str) -> bool:
    return bool(token) and not _has_letter(token)


class _State:
    __slots__ = ("text", "hits", "lexicon")

    def __init__(self, text: str, lexicon: Lexicon) -> None:
        self.text = text
        self.hits: list[RuleHit] = []
        self.lexicon = lexicon

    def apply(
        self,
        rule_id: str,
        new_text: str,
        evidence: Mapping[str, Any],
        *,
        detection_only: bool = False,
    ) -> None:
        if new_text == self.text and not detection_only:
            return
        self.hits.append(RuleHit(rule_id, self.text, new_text, dict(evidence)))
        self.text = new_text


def _rule_mojibake(state: _State) -> None:
    text = state.text
    replacements: list[str] = []
    for source, target in _MOJIBAKE:
        if source in text:
            text = text.replace(source, target)
            replacements.append(source)
    if replacements:
        state.apply("mojibake_repair", text, {"sequences": replacements})


def _rule_control_chars(state: _State) -> None:
    text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", "", state.text)
    if text != state.text:
        state.apply(
            "control_char_remove",
            text,
            {"removed": len(state.text) - len(text)},
        )
    text = re.sub(r"[\u200b\u200c\u200d\u2060\ufeff]", "", state.text)
    if text != state.text:
        state.apply(
            "zero_width_remove",
            text,
            {"removed": len(state.text) - len(text)},
        )


def _rule_soft_hyphen(state: _State) -> None:
    count = state.text.count("\u00ad")
    if count:
        state.apply(
            "soft_hyphen_remove",
            state.text.replace("\u00ad", ""),
            {"removed": count},
        )


def _rule_hyphen_breaks(state: _State) -> None:
    lexicon = state.lexicon
    joined: list[str] = []

    def join(match: re.Match[str]) -> str:
        candidate = match.group(1) + match.group(2)
        if lexicon.contains(candidate):
            joined.append(candidate)
            return candidate
        return match.group(0)

    line_pattern = re.compile(
        r"([A-Za-zÄÖÜäöüß]{3,})(?:-|\u00ad)\r?\n([a-zäöüß][A-Za-zÄÖÜäöüß]*)"
    )
    text = line_pattern.sub(join, state.text)
    if text != state.text:
        state.apply("linebreak_hyphen_join", text, {"joined": len(joined)})

    joined = []
    flat_pattern = re.compile(
        r"([A-Za-zÄÖÜäöüß]{3,})(?:-|\u00ad)[ \t]+([a-zäöüß][A-Za-zÄÖÜäöüß]*)"
    )
    new_text = flat_pattern.sub(join, state.text)
    if new_text != state.text:
        state.apply(
            "broken_hyphenation_join",
            new_text,
            {"joined": len(joined)},
        )


def _rule_nbsp(state: _State, lexicon: Lexicon) -> None:
    if "\u00a0" not in state.text:
        return
    options: list[str] = []
    for left, right in re.findall(
        r"(\S+)\u00a0(\S+)", state.text
    ):
        if lexicon.is_option(left) and lexicon.is_option(right):
            options.append(f"{_core(left)}|{_core(right)}")
    if options:
        state.apply(
            "nbsp_option_separator",
            state.text.replace("\u00a0", " "),
            {"separatedOptions": len(options)},
        )


def _rule_whitespace(state: _State) -> None:
    text = re.sub(
        r"[\s\u00a0\u2000-\u200a\u202f\u205f\u3000]+",
        " ",
        state.text,
        flags=re.UNICODE,
    ).strip()
    if text != state.text:
        state.apply("whitespace_collapse", text, {})


def _mixed_case_start(token: str) -> bool:
    if not token:
        return False
    first = token[0]
    return first.isupper() and bool(re.search(r"[a-zäöüß]", token[1:]))


def _fused_remainder_allowed(remainder: str, lexicon: Lexicon) -> str | None:
    core = _core(remainder)
    if not core:
        return None
    if lexicon.is_option(core):
        return "known_option"
    if _mixed_case_start(remainder):
        return "mixed_case"
    if (
        remainder[0].islower()
        and len(remainder) >= 3
        and lexicon.contains(remainder)
    ):
        return "lexicon_word"
    return None


def _glyph_is_protected(token: str, lexicon: Lexicon) -> bool:
    core = _core(token)
    if not core:
        return False
    folded = core.casefold()
    if folded in lexicon.glyph_protected:
        return True
    if lexicon.is_protected(core):
        return True
    return lexicon.contains(core)


def _rule_fused_option_boundary(state: _State) -> None:
    text, split = re.subn(
        r"(/(?:r|in|innen|n|e|er))(?=[A-ZÄÖÜ])", r"\1 ", state.text
    )
    if split:
        state.apply("fused_option_boundary", text, {"split": split})


def _rule_fused_glyph(state: _State, lexicon: Lexicon) -> None:
    if not lexicon.glyphs:
        return
    tokens = state.text.split(" ")
    out: list[str] = []
    hits: list[dict[str, Any]] = []
    for index, token in enumerate(tokens):
        if not token or token[0] not in lexicon.glyphs:
            out.append(token)
            continue
        if _glyph_is_protected(token, lexicon):
            out.append(token)
            continue
        if len(token) == 1:
            if index + 1 >= len(tokens):
                out.append(token)
                continue
            following = tokens[index + 1]
            following_core = _core(following)
            if token.islower():
                allowed = lexicon.is_option(following_core)
            else:
                allowed = (
                    lexicon.is_option(following_core)
                    or following_core.casefold() in _FUNCTION_WORDS
                    or _mixed_case_start(following)
                )
            if allowed:
                hits.append(
                    {"glyph": token, "reason": "separated_glyph", "index": index}
                )
                continue
            out.append(token)
            continue
        reason = _fused_remainder_allowed(token[1:], lexicon)
        if reason is not None:
            hits.append(
                {"glyph": token[0], "reason": reason, "index": index}
            )
            out.append(token[1:])
            continue
        out.append(token)
    if hits:
        state.apply(
            "fused_checkbox_glyph",
            " ".join(out),
            {"removed": len(hits), "glyphs": [h["glyph"] for h in hits], "reasons": sorted({h["reason"] for h in hits})},
        )


def _slash_morphology(token: str, lexicon: Lexicon) -> tuple[str, str, float] | None:
    if "/" in token or "l" not in token or _has_digit(token):
        return None
    found: list[tuple[float, str, str]] = []
    for index, char in enumerate(token):
        if char != "l":
            continue
        candidate = token[:index] + "/" + token[index + 1 :]
        prefix, _, suffix = candidate.partition("/")
        if len(prefix) < 4:
            continue
        if not lexicon.contains(prefix):
            continue
        if suffix.casefold() not in _SLASH_SUFFIXES:
            continue
        score = fuzz.ratio(token.casefold(), candidate.casefold())
        if score < 85:
            continue
        found.append((score, candidate, "l->/"))
    if len(found) == 1:
        return found[0]
    return None


def _confirmed_token_change(token: str, lexicon: Lexicon) -> tuple[str, str, float] | None:
    core = _core(token)
    if not core or _has_digit(core) or _is_numeric_like(core):
        return None
    if lexicon.contains(core):
        return None
    candidates: list[tuple[float, str, str]] = []

    slash = _slash_morphology(token, lexicon)
    if slash is not None:
        candidates.append(slash)

    for source, target in _CONFUSIONS:
        start = 0
        while True:
            at = token.find(source, start)
            if at < 0:
                break
            candidate = token[:at] + target + token[at + len(source) :]
            candidate_core = _core(candidate)
            if (
                candidate_core
                and lexicon.contains(candidate_core)
                and _has_letter(candidate_core)
            ):
                score = fuzz.ratio(core.casefold(), candidate_core.casefold())
                if score >= 90:
                    candidates.append((score, candidate, f"{source}->{target}"))
            start = at + 1
    if not candidates:
        return None
    candidates.sort(key=lambda item: (-item[0], item[1], item[2]))
    if len(candidates) > 1 and candidates[0][0] == candidates[1][0]:
        return None
    best = candidates[0]
    return best[1], best[2], best[0]


def _rule_similar_character(state: _State, lexicon: Lexicon) -> None:
    if not lexicon.words:
        return
    tokens = state.text.split(" ")
    out: list[str] = []
    changes: list[dict[str, Any]] = []
    for token in tokens:
        change = _confirmed_token_change(token, lexicon)
        if change is None:
            out.append(token)
        else:
            candidate, confusion, score = change
            changes.append(
                {"confusion": confusion, "score": round(score, 1)}
            )
            out.append(candidate)
    if changes:
        state.apply(
            "similar_character",
            " ".join(out),
            {"changes": len(changes), "confusions": [c["confusion"] for c in changes]},
        )


def _umlaut_variants(token: str) -> list[tuple[str, str]]:
    variants: list[tuple[str, str]] = []
    for pair in (("ae", "ä"), ("oe", "ö"), ("ue", "ü")):
        source, target = pair
        if source in token:
            variants.append((token.replace(source, target, 1), f"{source}->{target}"))
        capital = source.capitalize()
        if capital in token:
            variants.append(
                (token.replace(capital, target.upper(), 1), f"{capital}->{target.upper()}")
            )
    if "ss" in token:
        variants.append((token.replace("ss", "ß", 1), "ss->ß"))
    for plain, umlaut in (("a", "ä"), ("o", "ö"), ("u", "ü")):
        for index, char in enumerate(token):
            if char == plain:
                variants.append(
                    (token[:index] + umlaut + token[index + 1 :], f"{plain}->{umlaut}")
                )
            elif char == plain.upper():
                variants.append(
                    (token[:index] + umlaut.upper() + token[index + 1 :], f"{char}->{umlaut.upper()}")
                )
    return variants


def _rule_broken_umlaut(state: _State, lexicon: Lexicon) -> None:
    if not lexicon.words:
        return
    tokens = state.text.split(" ")
    out: list[str] = []
    changes: list[dict[str, Any]] = []
    for token in tokens:
        core = _core(token)
        if (
            len(core) < 3
            or _has_digit(token)
            or "-" in core
            or "/" in core
            or core.isupper()
            or lexicon.contains(core)
        ):
            out.append(token)
            continue
        accepted: list[tuple[float, str, str]] = []
        for candidate, kind in _umlaut_variants(token):
            candidate_core = _core(candidate)
            if not lexicon.contains(candidate_core):
                continue
            score = fuzz.ratio(core.casefold(), candidate_core.casefold())
            if score < 70:
                continue
            accepted.append((score, candidate, kind))
        unique = sorted({(round(s, 1), c, k) for s, c, k in accepted})
        if len(unique) != 1:
            out.append(token)
            continue
        score, candidate, kind = unique[0]
        changes.append({"kind": kind, "score": score})
        out.append(candidate)
    if changes:
        state.apply(
            "broken_umlaut",
            " ".join(out),
            {"changes": len(changes), "kinds": sorted({c["kind"] for c in changes})},
        )


def _rule_fused_options(state: _State, lexicon: Lexicon) -> None:
    if not lexicon.options:
        return
    tokens = state.text.split(" ")
    out: list[str] = []
    runs: list[list[str]] = []
    index = 0
    while index < len(tokens):
        end = index
        while end < len(tokens) and lexicon.is_option(_core(tokens[end])):
            end += 1
        if end - index >= 2 and all(
            _core(t).casefold() in _ATOMIC_OPTIONS for t in tokens[index:end]
        ):
            runs.append([_core(t) for t in tokens[index:end]])
            out.append(" / ".join(tokens[index:end]))
            index = end
        else:
            out.append(tokens[index])
            index += 1
    if runs:
        state.apply(
            "fused_answer_options",
            " ".join(out),
            {"runs": len(runs), "options": [len(run) for run in runs]},
        )


def _rule_incomplete_caption(state: _State, next_line: str | None) -> None:
    tokens = state.text.split(" ")
    if not tokens:
        return
    final = _core(tokens[-1]).casefold()
    if final not in _TRAILING_CONNECTORS:
        return
    if next_line and next_line.strip():
        continuation = re.sub(r"\s+", " ", next_line).strip()
        state.apply(
            "incomplete_caption_join",
            f"{state.text} {continuation}",
            {"connector": final},
        )
    else:
        state.apply(
            "incomplete_caption",
            state.text,
            {"connector": final},
            detection_only=True,
        )


def normalize_text(
    observation: str | TextObservation,
    *,
    lexicon: Lexicon | None = None,
    field_type: str | None = None,
    next_line: str | None = None,
) -> NormalizationResult:
    """Normalize one OCR text observation; the raw text is always preserved."""
    if isinstance(observation, TextObservation):
        text = observation.text
        if field_type is None:
            field_type = observation.field_type
        if next_line is None:
            next_line = observation.next_line
    else:
        text = observation
    lex = lexicon if lexicon is not None else Lexicon.empty()
    state = _State(text, lex)

    _rule_mojibake(state)
    _rule_control_chars(state)
    _rule_hyphen_breaks(state)
    _rule_soft_hyphen(state)
    _rule_nbsp(state, lex)
    _rule_whitespace(state)
    if field_type not in _GUARDED_FIELD_TYPES:
        _rule_fused_option_boundary(state)
        _rule_fused_glyph(state, lex)
        _rule_similar_character(state, lex)
        _rule_broken_umlaut(state, lex)
        _rule_fused_options(state, lex)
        _rule_incomplete_caption(state, next_line)
    else:
        _rule_incomplete_caption(state, next_line)
    _rule_whitespace(state)

    return NormalizationResult(
        raw_text=text,
        normalized_text=state.text,
        hits=tuple(state.hits),
    )
