import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from recognition_optimizer.assignment.blocks import build_blocks  # noqa: E402
from recognition_optimizer.assignment.model import TextObservation  # noqa: E402
from recognition_optimizer.geometry.raster import DetectedField  # noqa: E402
from recognition_optimizer.schema import Box  # noqa: E402

import table_recall_lab as lab  # noqa: E402


def block(text, x=100.0, y=0.0, width=60.0, height=9.36):
    observation = TextObservation(
        id="o-0",
        page_index=0,
        index=0,
        text=text,
        box=Box(x, y, width, height),
        source="ocr-control",
    )
    return build_blocks([observation])[0]


def candidate(height, surface="multiline"):
    return DetectedField(
        page_index=0,
        x=100.0,
        y=150.0,
        w=180.0,
        h=height,
        kind="text",
        surface=surface,
        evidence={"cell_h": height / 0.8},
    )


class OcrWordTest(unittest.TestCase):
    def test_loads_points_and_keeps_text(self):
        run = {
            "ocrDiagnostics": {
                "pages": [
                    {
                        "pageIndex": 0,
                        "lines": [
                            {"text": "Euro", "rect": {"x": 10.0, "y": 20.0, "width": 15.0, "height": 6.0}},
                        ],
                    }
                ]
            }
        }
        words = lab.load_ocr_words(run)
        self.assertEqual(len(words), 1)
        word = words[0][0]
        self.assertEqual(word.text, "Euro")
        self.assertAlmostEqual(word.x0, 10.0)
        self.assertAlmostEqual(word.y0, 20.0)
        self.assertAlmostEqual(word.x1, 25.0)
        self.assertAlmostEqual(word.y1, 26.0)

    def test_rejects_missing_diagnostics(self):
        with self.assertRaises(SystemExit):
            lab.load_ocr_words({})


class TextRoleTest(unittest.TestCase):
    def test_unit_annotations(self):
        self.assertEqual(lab.classify_text_role("Euro"), "unit")
        self.assertEqual(lab.classify_text_role("- in Euro -"), "unit")
        self.assertEqual(lab.classify_text_role("(Angabe in Euro)"), "unit")
        self.assertEqual(lab.classify_text_role("Betrag in Euro"), "header")

    def test_instruction_and_caption(self):
        instruction = (
            "Bitte fuellen Sie den Antrag vollstaendig in Druckschrift aus und "
            "kreuzen Sie zutreffende Kaestchen an."
        )
        self.assertEqual(lab.classify_text_role(instruction), "instruction")
        self.assertEqual(lab.classify_text_role("Eingangsstempel"), "header")
        self.assertEqual(
            lab.classify_text_role("Wenn ja, wer? (Name, Vorname)"), "caption"
        )


class GateTest(unittest.TestCase):
    def test_single_word_header_over_tall_band_is_rejected(self):
        keep, reason, role = lab.gate_role(candidate(84.24), block("Eingangsstempel"))
        self.assertFalse(keep)
        self.assertEqual(reason, "single-word-header-over-tall-band")
        self.assertEqual(role, "header")

    def test_multi_word_header_over_tall_band_is_kept(self):
        keep, _reason, _role = lab.gate_role(
            candidate(84.24), block("Anschrift der Wohngeldbehoerde")
        )
        self.assertTrue(keep)

    def test_single_word_header_over_short_band_is_kept(self):
        keep, _reason, _role = lab.gate_role(
            candidate(21.24, surface="table_cell"), block("Geburtsdatum", height=6.12)
        )
        self.assertTrue(keep)

    def test_unit_is_trustworthy_except_in_strict_variant(self):
        euro = block("Euro", height=5.76)
        keep, reason, role = lab.gate_role(candidate(11.52, surface="table_cell"), euro)
        self.assertTrue(keep)
        self.assertEqual(reason, "unit-evidence")
        self.assertEqual(role, "unit")

        strict_keep, strict_reason, _ = lab.gate_role(
            candidate(11.52, surface="table_cell"), euro, strict_unit=True
        )
        self.assertFalse(strict_keep)
        self.assertEqual(strict_reason, "unit-only")


class MetricTest(unittest.TestCase):
    def test_metric_block(self):
        metrics = lab.metric_block(tp=353, predictions=361, total=388)
        self.assertEqual(metrics["fp"], 8)
        self.assertEqual(metrics["fn"], 35)
        self.assertAlmostEqual(metrics["recall"], 353 / 388, places=6)
        self.assertAlmostEqual(metrics["precision"], 353 / 361, places=6)


if __name__ == "__main__":
    unittest.main()
