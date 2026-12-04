import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import cv2
import numpy as np
from recognition_optimizer.geometry.pdf_geometry import Word
from recognition_optimizer.geometry.raster import DetectorConfig, detect_page_fields, page_px

SCALE = 200.0 / 72.0
WIDTH_PT, HEIGHT_PT = 400.0, 300.0


def blank_page():
    width_px, height_px = page_px(WIDTH_PT, HEIGHT_PT, 200.0)
    return np.full((height_px, width_px), 255, dtype=np.uint8)


def pt(x, y):
    return (int(round(x * SCALE)), int(round(y * SCALE)))


def fixture():
    image = blank_page()
    cv2.rectangle(image, pt(50, 50), pt(250, 100), 0, 2)
    cv2.putText(image, "Name", pt(55, 62), cv2.FONT_HERSHEY_SIMPLEX, 0.4, 0, 1, cv2.LINE_AA)
    cv2.rectangle(image, pt(300, 50), pt(310, 60), 0, 2)
    cv2.line(image, pt(50, 200), pt(200, 200), 0, 2)
    cv2.putText(image, "Wann", pt(55, 195), cv2.FONT_HERSHEY_SIMPLEX, 0.4, 0, 1, cv2.LINE_AA)
    cv2.putText(image, "Ort", pt(50, 262), cv2.FONT_HERSHEY_SIMPLEX, 0.5, 0, 1, cv2.LINE_AA)
    cv2.rectangle(image, pt(200, 248), pt(203, 264), 0, -1)
    words = [
        Word(55, 50, 80, 62, "Name"),
        Word(314, 50, 330, 60, "opt"),
        Word(55, 188, 80, 198, "Wann"),
        Word(50, 250, 70, 263, "Ort"),
    ]
    return image, words


class RasterDetectorTest(unittest.TestCase):
    def detect(self, image, words, config=None):
        return detect_page_fields(image, WIDTH_PT, HEIGHT_PT, 0, words, config or DetectorConfig())

    def test_detects_option_square_cell_underline_and_whitespace(self):
        image, words = fixture()
        fields = self.detect(image, words)
        surfaces = {field.surface for field in fields}
        self.assertIn("checkbox", surfaces)
        self.assertIn("writing_line", surfaces)
        self.assertIn("whitespace", surfaces)
        self.assertTrue(any(field.surface in ("table_cell", "multiline") for field in fields))

        checkbox = [field for field in fields if field.kind == "checkbox"][0]
        self.assertAlmostEqual(checkbox.x, 300, delta=2)
        self.assertAlmostEqual(checkbox.y, 50, delta=2)
        self.assertAlmostEqual(checkbox.w, 12, delta=2)

        cell = [field for field in fields if field.surface in ("table_cell", "multiline")][0]
        self.assertAlmostEqual(cell.x, 54, delta=3)
        self.assertAlmostEqual(cell.y, 53.6, delta=4)
        self.assertGreater(cell.w, 150)
        self.assertGreater(cell.h, 25)

    def test_blank_page_produces_no_candidates(self):
        self.assertEqual(self.detect(blank_page(), []), [])

    def test_all_ink_page_produces_no_candidates(self):
        image = np.zeros_like(blank_page())
        self.assertEqual(self.detect(image, []), [])

    def test_glyph_counter_inside_a_word_is_not_a_checkbox(self):
        image = blank_page()
        # A small square hole surrounded by ink, with a word box over it: a
        # glyph counter, not a drawn option square.
        cv2.rectangle(image, pt(100, 100), pt(108, 108), 0, 1)
        words = [Word(96, 96, 112, 112, "o")]
        fields = self.detect(image, words)
        self.assertEqual([f for f in fields if f.kind == "checkbox"], [])

    def test_detection_is_deterministic(self):
        image, words = fixture()
        first = [f.as_tuple() + (f.surface,) for f in self.detect(image, words)]
        second = [f.as_tuple() + (f.surface,) for f in self.detect(image, words)]
        self.assertEqual(first, second)

    def test_degenerate_image_does_not_raise(self):
        image = np.full((12, 12), 255, dtype=np.uint8)
        self.assertEqual(detect_page_fields(image, 5, 5, 0, []), [])


if __name__ == "__main__":
    unittest.main()
