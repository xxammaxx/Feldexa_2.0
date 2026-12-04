import unittest, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from recognition_optimizer.textnorm.rules import normalize_text

class TextNormTest(unittest.TestCase):
    def test_fused_checkbox_glyph_keeps_raw(self):
        r = normalize_text("O ja", lexicon=None)
        self.assertIn("O ja", r.raw_text)
        self.assertTrue(r.normalized_text)
    def test_digits_are_never_rewritten(self):
        r = normalize_text("Betrag 1.234,56 EUR", lexicon=None)
        self.assertEqual(r.normalized_text, "Betrag 1.234,56 EUR")
    def test_deterministic(self):
        a = normalize_text("Verwandt- schaft", lexicon=None).normalized_text
        b = normalize_text("Verwandt- schaft", lexicon=None).normalized_text
        self.assertEqual(a, b)

if __name__ == "__main__": unittest.main()
