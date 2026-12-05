import unittest

from recognition_optimizer.geometry.false_candidates import (
    CandidateEvidence,
    is_printed_graphic,
)


def candidate(**kw):
    base = dict(kind="text", width_pt=100, height_pt=30, fill_ratio=1.0,
                ink_fraction=0.0, surface="hole", evidence="structural")
    base.update(kw)
    return CandidateEvidence(**base)


class PrintedGraphicTest(unittest.TestCase):
    def test_symbol_counter_is_rejected(self):
        # Measured U+F034 clipboard counter on T403: 8.25 x 23 pt,
        # 92.5 % white, 4.3 % interior ink.
        self.assertTrue(is_printed_graphic(candidate(
            width_pt=8.25, height_pt=23.0, fill_ratio=0.925,
            ink_fraction=0.043, surface="underlineBand")))

    def test_rotated_stamp_is_rejected(self):
        # Measured "Stand: Januar 2023" stamp: 25.9 x 80.4 pt,
        # 93.7 % white, 4.1 % interior ink.
        self.assertTrue(is_printed_graphic(candidate(
            width_pt=25.875, height_pt=80.375, fill_ratio=0.937,
            ink_fraction=0.041, surface="hole")))

    def test_empty_narrow_field_is_kept(self):
        # A genuine narrow writing field is pure white.
        self.assertFalse(is_printed_graphic(candidate(
            width_pt=12.0, height_pt=40.0, fill_ratio=1.0,
            ink_fraction=0.0, surface="hole")))

    def test_empty_rotated_field_is_kept(self):
        self.assertFalse(is_printed_graphic(candidate(
            width_pt=10.0, height_pt=60.0, fill_ratio=0.999,
            ink_fraction=0.001, surface="underlineBand")))

    def test_checkbox_is_never_filtered(self):
        self.assertFalse(is_printed_graphic(candidate(
            kind="checkbox", width_pt=9.375, height_pt=9.375,
            fill_ratio=1.0, ink_fraction=0.0)))

    def test_table_cell_with_printed_mask_is_kept(self):
        # A framed table cell may carry a printed date/number mask.
        self.assertFalse(is_printed_graphic(candidate(
            width_pt=20.0, height_pt=40.0, fill_ratio=0.95,
            ink_fraction=0.05, surface="gridCell")))

    def test_native_field_is_kept(self):
        self.assertFalse(is_printed_graphic(candidate(
            width_pt=20.0, height_pt=40.0, fill_ratio=0.95,
            ink_fraction=0.05, evidence="native")))

    def test_wide_field_with_printed_mask_is_kept(self):
        # A date mask in a normal writing cell is wider than tall.
        self.assertFalse(is_printed_graphic(candidate(
            width_pt=60.0, height_pt=20.0, fill_ratio=0.95,
            ink_fraction=0.05, surface="bottomCaption")))


if __name__ == "__main__":
    unittest.main()
