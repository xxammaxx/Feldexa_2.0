import unittest

from info_loss.textnorm import (
    cer,
    character_recall,
    exact_word_recall,
    fold_text,
    fuzzy_word_recall,
    levenshtein,
)


class TextNormTest(unittest.TestCase):
    def test_fold_text_handles_german_print_variants(self):
        self.assertEqual(fold_text("Wohngeld-Berechtigte Person:"), "wohngeld berechtigte person")
        self.assertEqual(fold_text("Straße / Größe"), "strasse groesse")

    def test_levenshtein_and_cer(self):
        self.assertEqual(levenshtein("kitten", "sitting"), 3)
        self.assertAlmostEqual(cer("abc", "abc"), 0.0)
        self.assertAlmostEqual(cer("abcd", "abxd"), 0.25)

    def test_character_recall_is_bounded(self):
        self.assertEqual(character_recall("abcd", "abcd"), 1.0)
        self.assertEqual(character_recall("abcd", "wxyz"), 0.0)

    def test_exact_and_fuzzy_word_recall(self):
        reference = ["name", "anschrift", "geburtsdatum"]
        self.assertAlmostEqual(exact_word_recall(reference, ["name", "anschrift"]), 2 / 3)
        recall, fuzzy = fuzzy_word_recall(reference, ["name", "anschrift", "geburtsdaturn"])
        self.assertEqual(fuzzy, 1)
        self.assertAlmostEqual(recall, 1.0)
        # One OCR token cannot satisfy two reference tokens.
        recall, fuzzy = fuzzy_word_recall(["name", "name"], ["name"])
        self.assertAlmostEqual(recall, 0.5)
        self.assertEqual(fuzzy, 0)


if __name__ == "__main__":
    unittest.main()
