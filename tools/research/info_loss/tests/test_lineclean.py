import unittest

import numpy as np

from info_loss.lineclean import ink_retention, otsu_threshold, remove_ruling_lines


class LineCleanTest(unittest.TestCase):
    def test_long_rule_is_removed_and_text_stays(self):
        gray = np.full((160, 320), 255, dtype=np.uint8)
        # A one-pixel horizontal rule and a one-pixel vertical rule.
        gray[80, 20:300] = 0
        gray[20:140, 250] = 0
        # Two text-sized ink blocks.
        gray[40:52, 40:48] = 0
        gray[100:112, 120:128] = 0
        before = gray.copy()
        result = remove_ruling_lines(gray, dpi=200)
        self.assertGreater(result.stats["linePixels"], 300)
        self.assertTrue(result.gray[80, 20:300].min() > 200)
        self.assertTrue(result.gray[20:140, 250].min() > 200)
        self.assertEqual(result.gray[40:52, 40:48].min(), 0)
        self.assertEqual(result.gray[100:112, 120:128].min(), 0)
        kept, total, retention = ink_retention(
            before,
            result.gray,
            [(40, 40, 48, 52), (120, 100, 128, 112)],
        )
        self.assertEqual(total, 2 * 8 * 12)
        self.assertEqual(kept, total)
        self.assertEqual(retention, 1.0)

    def test_otsu_threshold_separates_bimodal_page(self):
        gray = np.full((64, 64), 250, dtype=np.uint8)
        gray[16:48, 16:48] = 20
        self.assertTrue(0 < otsu_threshold(gray) < 250)


if __name__ == "__main__":
    unittest.main()
