"""Full unit and negative tests for deterministic OCR text normalization.

Every test pins one observable contract of ``textnorm/rules.py``:

* the raw observation is preserved verbatim and every applied rule records a
  before/after chain that reconstructs the normalized text;
* numbers, amounts, dates and names are never rewritten;
* a rule may only change a token when the closed lexicon supports exactly one
  candidate, so fuzz matches never invent text and ties stay unresolved;
* guarded field types (number, date, checkbox, signature) keep every
  word-level rewrite away from their values;
* the output is deterministic and rule ids follow the documented order.

The rule tests use a tiny explicit :class:`Lexicon` so each contract is
independent of the current repo vocabulary. Two integration tests load the
real lexicon from the Feldexa sources.
"""
from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.textnorm.lexicon import (
    Lexicon,
    load_repo_lexicon,
    resolve_repo_root,
)
from recognition_optimizer.textnorm.rules import (
    ALL_RULE_IDS,
    TextObservation,
    fold_for_comparison,
    normalize_text,
)


def _lexicon(
    words: tuple[str, ...] = (),
    options: tuple[str, ...] = (),
    glyphs: tuple[str, ...] = (),
    protected: tuple[str, ...] = (),
) -> Lexicon:
    return Lexicon(
        words=frozenset(words),
        options=frozenset(options),
        glyphs=frozenset(glyphs),
        protected=frozenset(protected),
    )


#: One known compound so hyphen and similar-character tests stay explicit.
HYPHEN_LEXICON = _lexicon(words=("weiterleistungsantrag",))

#: Checkbox glyph plus the closed yes/no options used by the fused-glyph rule.
GLYPH_LEXICON = _lexicon(
    words=("immobilien", "divers", "unter", "ohne", "nichteheliche", "ort"),
    options=("ja", "nein", "divers", "keine"),
    glyphs=("O", "\\", "|", "n", "D", "I", "J", "N", "U"),
)

#: Umlaut spellings accepted by the broken-umlaut rule.
UMLAUT_LEXICON = _lexicon(
    words=(
        "übung",
        "müller",
        "fläche",
        "ärger",
        "öffnung",
        "äusserst",
        "überweisung",
        "grösse",
        "erhoehung",
        "aenderung",
    )
)


class RawEvidenceTest(unittest.TestCase):
    def test_raw_text_and_rule_chain_reconstruct_normalized_text(self):
        samples = [
            ("Wohngeldnummer â€“ Antrag", None),
            ("\x07Text\u200b mit\u00a0Leerzeichen", None),
            ("Weiterleistungs-\nantrag", HYPHEN_LEXICON),
            ("Weiterleistungs- antrag", HYPHEN_LEXICON),
            ("Ver\u00adwandt", None),
            ("O ja", GLYPH_LEXICON),
            ("WeiterIeistungsantrag", HYPHEN_LEXICON),
            ("Mueller", UMLAUT_LEXICON),
            ("ja nein", GLYPH_LEXICON),
            ("Erhöhung der", None),
        ]
        for raw, lexicon in samples:
            with self.subTest(raw=raw):
                result = normalize_text(raw, lexicon=lexicon)
                self.assertEqual(result.raw_text, raw)
                self.assertIsInstance(result.normalized_text, str)
                if not result.hits:
                    self.assertEqual(result.normalized_text, raw)
                    continue
                self.assertEqual(result.hits[0].before, raw)
                for previous, current in zip(result.hits, result.hits[1:]):
                    self.assertEqual(previous.after, current.before)
                self.assertEqual(result.hits[-1].after, result.normalized_text)

    def test_to_dict_is_json_serializable_and_auditable(self):
        result = normalize_text("O ja", lexicon=GLYPH_LEXICON)
        data = result.to_dict()
        json.dumps(data)
        self.assertEqual(data["rawText"], "O ja")
        self.assertEqual(data["normalizedText"], "ja")
        self.assertTrue(data["changed"])
        self.assertEqual(data["ruleIds"], ["fused_checkbox_glyph"])
        self.assertEqual(data["hits"][0]["ruleId"], "fused_checkbox_glyph")
        self.assertTrue(data["hits"][0]["changed"])

    def test_empty_and_blank_inputs_stay_raw(self):
        for raw in ("", " ", "\t\n"):
            with self.subTest(raw=raw):
                result = normalize_text(raw)
                self.assertEqual(result.raw_text, raw)
                self.assertEqual(result.normalized_text, "")

    def test_detection_only_hit_keeps_text_and_is_reported(self):
        result = normalize_text("Erhöhung der")
        self.assertFalse(result.changed)
        self.assertIn("incomplete_caption", result.rule_ids)
        self.assertEqual(result.detection_only_rule_ids, ("incomplete_caption",))
        self.assertFalse(result.hits[0].changed)


class ProtectedValueTest(unittest.TestCase):
    def test_amounts_dates_and_names_are_not_rewritten(self):
        samples = [
            "1.234,56 EUR",
            "12.345,67 €",
            "31.12.2024",
            "01.02.2025",
            "0,5 %",
            "IBAN DE89 3704 0044 0532 0130 00",
            "Tel. 089/123456",
            "Konto 123 456 789",
            "Müller, Hans",
            "Hans Müller-Lüdenscheidt",
            "Wohngeldnummer 12345",
        ]
        for raw in samples:
            with self.subTest(raw=raw):
                result = normalize_text(raw, lexicon=HYPHEN_LEXICON)
                self.assertEqual(result.normalized_text, raw)
                self.assertFalse(any(hit.changed for hit in result.hits))

    def test_tokens_with_digits_are_never_fuzzy_rewritten(self):
        # ``Wohngeld0rdnung`` would be one confusion away from a lexicon word,
        # but the digit makes the token ineligible for any word-level rule.
        lexicon = _lexicon(words=("wohngeldordnung",), glyphs=("O",))
        result = normalize_text("Wohngeld0rdnung", lexicon=lexicon)
        self.assertEqual(result.normalized_text, "Wohngeld0rdnung")
        self.assertEqual(result.rule_ids, ())

    def test_guarded_field_types_skip_word_level_rewrites(self):
        raw = "O ja Mueller WeiterIeistungsantrag ja nein"
        for field_type in ("number", "date", "checkbox", "signature"):
            with self.subTest(field_type=field_type):
                result = normalize_text(
                    raw, lexicon=GLYPH_LEXICON, field_type=field_type
                )
                self.assertEqual(result.normalized_text, raw)
                self.assertFalse(any(hit.changed for hit in result.hits))

    def test_text_field_type_allows_word_level_rewrites(self):
        result = normalize_text(
            "O ja Mueller WeiterIeistungsantrag ja nein",
            lexicon=GLYPH_LEXICON,
            field_type="text",
        )
        self.assertNotEqual(result.normalized_text, result.raw_text)
        for rule_id in (
            "fused_checkbox_glyph",
            "fused_answer_options",
        ):
            self.assertIn(rule_id, result.rule_ids)


class MojibakeAndControlTest(unittest.TestCase):
    def test_mojibake_repair(self):
        result = normalize_text("Wohngeldnummer â€“ Bitte")
        self.assertEqual(result.normalized_text, "Wohngeldnummer – Bitte")
        self.assertEqual(result.rule_ids, ("mojibake_repair",))
        self.assertEqual(result.hits[0].evidence["sequences"], ["â€“"])

    def test_mojibake_umlaut_and_degree(self):
        self.assertEqual(
            normalize_text("Ã¤").normalized_text, "ä"
        )
        self.assertEqual(
            normalize_text("Â°C").normalized_text, "°C"
        )

    def test_control_and_zero_width_characters_are_removed(self):
        result = normalize_text("\x07Wo\u200bhnung")
        self.assertEqual(result.normalized_text, "Wohnung")
        self.assertEqual(result.rule_ids, ("control_char_remove", "zero_width_remove"))

    def test_soft_hyphen_is_removed(self):
        result = normalize_text("Ver\u00adwandt")
        self.assertEqual(result.normalized_text, "Verwandt")
        self.assertEqual(result.rule_ids, ("soft_hyphen_remove",))
        self.assertEqual(result.hits[0].evidence["removed"], 1)

    def test_whitespace_is_collapsed_and_trimmed(self):
        result = normalize_text("  Wohnung \t Nr.  5  ")
        self.assertEqual(result.normalized_text, "Wohnung Nr. 5")
        self.assertEqual(result.rule_ids, ("whitespace_collapse",))

    def test_nbsp_between_options_is_flagged_then_separated(self):
        result = normalize_text("ja\u00a0nein", lexicon=GLYPH_LEXICON)
        self.assertIn("nbsp_option_separator", result.rule_ids)
        self.assertIn("fused_answer_options", result.rule_ids)
        self.assertEqual(result.normalized_text, "ja / nein")

    def test_nbsp_between_value_tokens_is_only_whitespace(self):
        result = normalize_text("Betrag\u00a0100")
        self.assertEqual(result.normalized_text, "Betrag 100")
        self.assertEqual(result.rule_ids, ("whitespace_collapse",))


class HyphenationTest(unittest.TestCase):
    def test_linebreak_hyphen_is_joined_only_for_lexicon_word(self):
        result = normalize_text(
            "Weiterleistungs-\nantrag", lexicon=HYPHEN_LEXICON
        )
        self.assertEqual(result.normalized_text, "Weiterleistungsantrag")
        self.assertEqual(result.rule_ids, ("linebreak_hyphen_join",))
        self.assertEqual(result.hits[0].evidence["joined"], 1)

    def test_flat_broken_hyphenation_is_joined_only_for_lexicon_word(self):
        result = normalize_text(
            "Weiterleistungs- antrag", lexicon=HYPHEN_LEXICON
        )
        self.assertEqual(result.normalized_text, "Weiterleistungsantrag")
        self.assertEqual(result.rule_ids, ("broken_hyphenation_join",))

    def test_unknown_compound_is_not_joined(self):
        result = normalize_text("Müller-\nweg", lexicon=HYPHEN_LEXICON)
        # The line is only collapsed; the compound stays split because the
        # lexicon does not contain ``Müllerweg`` here.
        self.assertEqual(result.normalized_text, "Müller- weg")
        self.assertNotIn("linebreak_hyphen_join", result.rule_ids)

    def test_uppercase_continuation_is_not_joined(self):
        result = normalize_text(
            "Weiterleistungs-\nAntrag", lexicon=HYPHEN_LEXICON
        )
        self.assertEqual(result.normalized_text, "Weiterleistungs- Antrag")
        self.assertNotIn("linebreak_hyphen_join", result.rule_ids)

    def test_digit_hyphen_break_is_not_joined(self):
        result = normalize_text("12-\n34", lexicon=HYPHEN_LEXICON)
        self.assertEqual(result.normalized_text, "12- 34")
        self.assertNotIn("linebreak_hyphen_join", result.rule_ids)

    def test_join_keeps_a_following_number_unchanged(self):
        lexicon = _lexicon(words=("müllerweg",))
        result = normalize_text("Müller-\nweg 12", lexicon=lexicon)
        self.assertEqual(result.normalized_text, "Müllerweg 12")
        self.assertIn("linebreak_hyphen_join", result.rule_ids)
        self.assertTrue(result.normalized_text.endswith(" 12"))


class FusedCheckboxGlyphTest(unittest.TestCase):
    def test_uppercase_glyph_before_option_is_dropped(self):
        for raw, expected in (
            ("O ja", "ja"),
            ("O nein", "nein"),
            ("D ja", "ja"),
        ):
            with self.subTest(raw=raw):
                result = normalize_text(raw, lexicon=GLYPH_LEXICON)
                self.assertEqual(result.normalized_text, expected)
                self.assertEqual(result.rule_ids, ("fused_checkbox_glyph",))
                self.assertEqual(result.hits[0].evidence["removed"], 1)
                self.assertEqual(result.hits[0].evidence["reasons"], ["separated_glyph"])

    def test_uppercase_glyph_before_function_word_is_dropped(self):
        result = normalize_text("O aus", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "aus")
        self.assertIn("fused_checkbox_glyph", result.rule_ids)

    def test_uppercase_glyph_before_mixed_case_word_is_dropped(self):
        result = normalize_text("O Immobilien", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "Immobilien")
        self.assertIn("fused_checkbox_glyph", result.rule_ids)

    def test_protected_words_keep_their_first_letter(self):
        for raw in ("Ort", "Immobilien", "divers", "nichteheliche"):
            with self.subTest(raw=raw):
                result = normalize_text(raw, lexicon=GLYPH_LEXICON)
                self.assertEqual(result.normalized_text, raw)
                self.assertEqual(result.rule_ids, ())

    def test_lowercase_glyph_is_only_dropped_before_an_option(self):
        result = normalize_text("o aus", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "o aus")
        self.assertNotIn("fused_checkbox_glyph", result.rule_ids)
        self.assertIn("incomplete_caption", result.detection_only_rule_ids)

    def test_glyph_without_lexicon_is_kept(self):
        result = normalize_text("O ja")
        self.assertEqual(result.normalized_text, "O ja")
        self.assertEqual(result.rule_ids, ())

    def test_only_one_glyph_is_removed_per_token(self):
        result = normalize_text("O ja", lexicon=GLYPH_LEXICON)
        self.assertNotIn("O", result.normalized_text)
        self.assertEqual(result.normalized_text.count(" "), 0)

    def test_glyph_then_fused_options_keeps_raw_evidence_chain(self):
        result = normalize_text("O ja nein", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "ja / nein")
        self.assertEqual(
            result.rule_ids, ("fused_checkbox_glyph", "fused_answer_options")
        )


class SimilarCharacterTest(unittest.TestCase):
    def test_confusion_is_corrected_when_one_lexicon_candidate_wins(self):
        result = normalize_text(
            "WeiterIeistungsantrag", lexicon=HYPHEN_LEXICON
        )
        self.assertEqual(result.normalized_text, "Weiterleistungsantrag")
        self.assertEqual(result.rule_ids, ("similar_character",))
        self.assertEqual(result.hits[0].evidence["confusions"], ["I->l"])

    def test_unknown_token_is_not_fuzz_rewritten(self):
        result = normalize_text("Steuernurnmer", lexicon=HYPHEN_LEXICON)
        self.assertEqual(result.normalized_text, "Steuernurnmer")
        self.assertEqual(result.rule_ids, ())

    def test_token_already_in_lexicon_is_not_touched(self):
        result = normalize_text(
            "weiterleistungsantrag", lexicon=HYPHEN_LEXICON
        )
        self.assertEqual(result.normalized_text, "weiterleistungsantrag")
        self.assertEqual(result.rule_ids, ())

    def test_equal_score_candidates_stay_unresolved(self):
        # Two lexicon words are each one confusion away from the token and
        # score identically; the rule must refuse to choose.
        tie = _lexicon(words=("aaaaaaaaaal0", "aaaaaaaaaaio"))
        result = normalize_text("aaaaaaaaaaI0", lexicon=tie)
        self.assertEqual(result.normalized_text, "aaaaaaaaaaI0")
        self.assertEqual(result.rule_ids, ())

    def test_guarded_field_type_keeps_confusion_token(self):
        result = normalize_text(
            "WeiterIeistungsantrag",
            lexicon=HYPHEN_LEXICON,
            field_type="number",
        )
        self.assertEqual(result.normalized_text, "WeiterIeistungsantrag")


class BrokenUmlautTest(unittest.TestCase):
    def test_umlaut_digraphs_and_ss_are_repaired(self):
        cases = (
            ("Uebung", "Übung", "Ue->Ü"),
            ("Mueller", "Müller", "ue->ü"),
            ("Flaeche", "Fläche", "ae->ä"),
            ("Aerger", "Ärger", "Ae->Ä"),
            ("Oeffnung", "Öffnung", "Oe->Ö"),
            ("Aeusserst", "Äusserst", "Ae->Ä"),
        )
        for raw, expected, kind in cases:
            with self.subTest(raw=raw):
                result = normalize_text(raw, lexicon=UMLAUT_LEXICON)
                self.assertEqual(result.normalized_text, expected)
                self.assertEqual(result.rule_ids, ("broken_umlaut",))
                self.assertIn(kind, result.hits[0].evidence["kinds"])

    def test_already_known_spelling_is_kept(self):
        result = normalize_text("Erhoehung", lexicon=UMLAUT_LEXICON)
        self.assertEqual(result.normalized_text, "Erhoehung")
        self.assertEqual(result.rule_ids, ())

    def test_ambiguous_spelling_is_not_resolved(self):
        # ``Aenderung`` produces the same candidate through two different
        # edits, so the rule reports no unique change.
        result = normalize_text("Aenderung", lexicon=UMLAUT_LEXICON)
        self.assertEqual(result.normalized_text, "Aenderung")
        self.assertEqual(result.rule_ids, ())

    def test_short_token_is_not_changed(self):
        result = normalize_text("Ue", lexicon=UMLAUT_LEXICON)
        self.assertEqual(result.normalized_text, "Ue")
        self.assertEqual(result.rule_ids, ())

    def test_token_with_digit_is_not_changed(self):
        result = normalize_text("Uebung2024", lexicon=UMLAUT_LEXICON)
        self.assertEqual(result.normalized_text, "Uebung2024")
        self.assertEqual(result.rule_ids, ())


class FusedAnswerOptionsTest(unittest.TestCase):
    def test_two_atomic_options_are_separated(self):
        result = normalize_text("ja nein", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "ja / nein")
        self.assertEqual(result.rule_ids, ("fused_answer_options",))
        self.assertEqual(result.hits[0].evidence, {"runs": 1, "options": [2]})

    def test_three_atomic_options_form_one_run(self):
        result = normalize_text("ja nein divers", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "ja / nein / divers")
        self.assertEqual(result.hits[0].evidence["options"], [3])

    def test_trailing_punctuation_is_preserved(self):
        result = normalize_text("ja nein.", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "ja / nein.")

    def test_non_option_word_stops_the_run(self):
        result = normalize_text("ja vielleicht", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "ja vielleicht")
        self.assertEqual(result.rule_ids, ())

    def test_non_atomic_option_phrase_is_not_split(self):
        result = normalize_text("keine Ahnung", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "keine Ahnung")
        self.assertEqual(result.rule_ids, ())

    def test_single_option_is_not_separated(self):
        result = normalize_text("ja", lexicon=GLYPH_LEXICON)
        self.assertEqual(result.normalized_text, "ja")
        self.assertEqual(result.rule_ids, ())

    def test_missing_lexicon_keeps_run(self):
        result = normalize_text("ja nein")
        self.assertEqual(result.normalized_text, "ja nein")
        self.assertEqual(result.rule_ids, ())


class FusedOptionBoundaryTest(unittest.TestCase):
    def test_gender_suffix_before_capital_is_split(self):
        result = normalize_text("Bürger/inAntrag")
        self.assertEqual(result.normalized_text, "Bürger/in Antrag")
        self.assertEqual(result.rule_ids, ("fused_option_boundary",))
        self.assertEqual(result.hits[0].evidence["split"], 1)

    def test_innen_suffix_is_split(self):
        result = normalize_text("Antragsteller/innenListe")
        self.assertEqual(result.normalized_text, "Antragsteller/innen Liste")

    def test_lowercase_continuation_is_not_split(self):
        result = normalize_text("Bürger/inantrag")
        self.assertEqual(result.normalized_text, "Bürger/inantrag")
        self.assertEqual(result.rule_ids, ())

    def test_plain_slash_word_is_not_split(self):
        result = normalize_text("Bürger/in")
        self.assertEqual(result.normalized_text, "Bürger/in")
        self.assertEqual(result.rule_ids, ())

    def test_guarded_field_type_does_not_split(self):
        result = normalize_text("Bürger/inAntrag", field_type="checkbox")
        self.assertEqual(result.normalized_text, "Bürger/inAntrag")


class IncompleteCaptionTest(unittest.TestCase):
    def test_trailing_connector_is_detection_only_without_next_line(self):
        result = normalize_text("Erhöhung der")
        self.assertEqual(result.normalized_text, "Erhöhung der")
        self.assertFalse(result.changed)
        self.assertEqual(result.detection_only_rule_ids, ("incomplete_caption",))
        self.assertEqual(result.hits[0].evidence["connector"], "der")

    def test_trailing_connector_with_next_line_is_joined(self):
        result = normalize_text("Erhöhung der", next_line="Personenzahl")
        self.assertEqual(result.normalized_text, "Erhöhung der Personenzahl")
        self.assertEqual(result.rule_ids, ("incomplete_caption_join",))
        self.assertEqual(result.hits[0].evidence["connector"], "der")

    def test_next_line_whitespace_is_collapsed(self):
        result = normalize_text("Erhöhung der", next_line="  Personen \t zahl ")
        self.assertEqual(result.normalized_text, "Erhöhung der Personen zahl")

    def test_trailing_punctuation_does_not_hide_connector(self):
        result = normalize_text("Erhöhung der:")
        self.assertEqual(result.normalized_text, "Erhöhung der:")
        self.assertEqual(result.detection_only_rule_ids, ("incomplete_caption",))

    def test_blank_next_line_is_not_joined(self):
        result = normalize_text("Erhöhung der", next_line="   ")
        self.assertEqual(result.normalized_text, "Erhöhung der")
        self.assertFalse(result.changed)
        self.assertEqual(result.detection_only_rule_ids, ("incomplete_caption",))

    def test_complete_caption_has_no_hit(self):
        result = normalize_text("Erhöhung der Personenzahl")
        self.assertEqual(result.rule_ids, ())

    def test_observation_object_carries_next_line(self):
        result = normalize_text(TextObservation(text="Summe von", next_line="Beträgen"))
        self.assertEqual(result.normalized_text, "Summe von Beträgen")
        self.assertEqual(result.rule_ids, ("incomplete_caption_join",))


class DeterminismTest(unittest.TestCase):
    SAMPLES = (
        ("Wohngeldnummer â€“ Antrag", None),
        ("Weiterleistungs-\nantrag", HYPHEN_LEXICON),
        ("O ja nein", GLYPH_LEXICON),
        ("WeiterIeistungsantrag", HYPHEN_LEXICON),
        ("Mueller", UMLAUT_LEXICON),
        ("Erhöhung der", None),
    )

    def test_repeated_runs_are_identical(self):
        for raw, lexicon in self.SAMPLES:
            with self.subTest(raw=raw):
                first = normalize_text(raw, lexicon=lexicon).to_dict()
                for _ in range(5):
                    self.assertEqual(
                        normalize_text(raw, lexicon=lexicon).to_dict(), first
                    )

    def test_rule_ids_follow_documented_order_and_are_unique(self):
        for raw, lexicon in self.SAMPLES:
            with self.subTest(raw=raw):
                result = normalize_text(raw, lexicon=lexicon)
                positions = [ALL_RULE_IDS.index(rule_id) for rule_id in result.rule_ids]
                self.assertEqual(positions, sorted(positions))
                self.assertEqual(len(result.rule_ids), len(set(result.rule_ids)))

    def test_fold_for_comparison_is_stable_and_never_returns_input(self):
        self.assertEqual(fold_for_comparison("Höhe der (Brutto-)"), "hoehe der brutto")
        self.assertEqual(fold_for_comparison(None), "")
        self.assertEqual(fold_for_comparison("  "), "")


class RepoLexiconIntegrationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = resolve_repo_root(Path(__file__))
        cls.lexicon = load_repo_lexicon(cls.root)

    def test_repo_lexicon_parses_sources(self):
        self.assertGreater(len(self.lexicon.words), 100)
        self.assertIn("ja", self.lexicon.options)
        self.assertIn("nein", self.lexicon.options)
        self.assertIn("O", self.lexicon.glyphs)
        self.assertEqual(
            set(self.lexicon.sources),
            {
                "suggestion_schema.keywordLexiconV1",
                "keyword_lexicon._keywordClasses",
                "label_observation.options",
                "label_observation.protected",
                "de_ocr.reference_words",
                "words",
            },
        )

    def test_repo_lexicon_load_is_deterministic(self):
        again = load_repo_lexicon(self.root)
        self.assertEqual(again.words, self.lexicon.words)
        self.assertEqual(again.options, self.lexicon.options)
        self.assertEqual(dict(again.sources), dict(self.lexicon.sources))

    def test_repo_lexicon_drives_glyph_and_umlaut_rules(self):
        glyph = normalize_text("O ja", lexicon=self.lexicon)
        self.assertEqual(glyph.normalized_text, "ja")
        umlaut = normalize_text("Uebung", lexicon=self.lexicon)
        self.assertEqual(umlaut.normalized_text, "Übung")
        similar = normalize_text("WeiterIeistungsantrag", lexicon=self.lexicon)
        self.assertEqual(similar.normalized_text, "Weiterleistungsantrag")


if __name__ == "__main__":
    unittest.main()
