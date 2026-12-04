import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from recognition_optimizer.geometry.pdf_geometry import PageGeometry, PdfGeometry, Rule, Word
from recognition_optimizer.geometry.structure import (
    Box, classify_field, classify_fields, cause_counts, features_for_field,
    intersection_over, iou, overlap_1d,
)


def field(fid, page, kind, x, y, w, h):
    return {"id": fid, "pageIndex": page, "type": kind,
            "rect": {"xPt": x, "yPt": y, "widthPt": w, "heightPt": h}}


def rule(kind, x0, y0, x1, y1, stroke=False):
    return Rule(x0=x0, y0=y0, x1=x1, y1=y1, kind="stroke" if stroke else "fill", width=0.72)


def page_with(rules, words=()):
    return PageGeometry(index=0, width_pt=500, height_pt=800, rules=list(rules), words=list(words))


class BoxHelpersTest(unittest.TestCase):
    def test_iou_identical_and_disjoint(self):
        self.assertEqual(iou(Box(0, 0, 10, 10), Box(0, 0, 10, 10)), 1.0)
        self.assertEqual(iou(Box(0, 0, 10, 10), Box(20, 0, 10, 10)), 0.0)

    def test_intersection_over_uses_second_box_area(self):
        self.assertEqual(intersection_over(Box(0, 0, 10, 10), Box(0, 0, 20, 20)), 0.25)

    def test_overlap_is_clamped(self):
        self.assertEqual(overlap_1d(0, 5, 10, 20), 0.0)
        self.assertEqual(overlap_1d(0, 10, 5, 20), 5.0)


class StructureClassificationTest(unittest.TestCase):
    def classify(self, fields, rules, words=()):
        page = page_with(rules, words)
        features = features_for_field(fields[0], page, fields)
        cause, _evidence = classify_field(features)
        return cause

    def test_checkbox_group(self):
        fields = [
            field("c1", 0, "checkbox", 10, 10, 7, 7),
            field("c2", 0, "checkbox", 22, 10, 7, 7),
        ]
        rules = [rule("x", 10, 10, 17, 17, True), rule("x", 22, 10, 29, 17, True)]
        self.assertEqual(self.classify(fields, rules), "checkbox_option_group")

    def test_standalone_checkbox(self):
        fields = [field("c1", 0, "checkbox", 10, 10, 7, 7)]
        rules = [rule("x", 10, 10, 17, 17, True)]
        self.assertEqual(self.classify(fields, rules), "checkbox_standalone_square")

    def test_table_cell_caption_band(self):
        fields = [
            field("t1", 0, "text", 10, 50, 100, 20),
            field("t2", 0, "text", 10, 75, 100, 20),
        ]
        rules = [rule("v", 10, 40, 11, 100), rule("v", 110, 40, 111, 100),
                 rule("h", 10, 50, 110, 51), rule("h", 10, 70, 110, 71)]
        self.assertEqual(self.classify(fields, rules), "table_cell_caption_band")

    def test_table_cell_writing_line(self):
        fields = [
            field("t1", 0, "text", 200, 50, 100, 20),
            field("t2", 0, "text", 200, 75, 100, 20),
        ]
        rules = [rule("v", 200, 40, 201, 100), rule("v", 300, 40, 301, 100),
                 rule("h", 200, 73.5, 300, 74.5)]
        self.assertEqual(self.classify(fields, rules), "table_cell_writing_line")

    def test_open_frame_with_column_neighbour(self):
        fields = [
            field("t1", 0, "text", 200, 150, 100, 20),
            field("t2", 0, "text", 200, 175, 100, 20),
        ]
        rules = [rule("v", 200, 140, 201, 200), rule("v", 300, 140, 301, 200)]
        self.assertEqual(self.classify(fields, rules), "table_cell_open_frame")

    def test_multiline_type(self):
        fields = [field("m1", 0, "multiline", 10, 300, 200, 40)]
        self.assertEqual(self.classify(fields, []), "multiline_area")

    def test_standalone_writing_line(self):
        fields = [field("t1", 0, "text", 10, 400, 100, 18)]
        rules = [rule("h", 10, 418, 110, 419)]
        self.assertEqual(self.classify(fields, rules), "writing_line")

    def test_borderless_whitespace(self):
        fields = [field("t1", 0, "text", 10, 500, 100, 20)]
        self.assertEqual(self.classify(fields, []), "borderless_whitespace")

    def test_printed_glyph_inside(self):
        fields = [field("t1", 0, "text", 10, 600, 100, 20)]
        words = [Word(x0=20, y0=605, x1=40, y1=613, text="TT")]
        self.assertEqual(self.classify(fields, [], words), "printed_glyph_inside")

    def test_overlapping_components(self):
        fields = [
            field("t1", 0, "text", 10, 700, 100, 20),
            field("t2", 0, "text", 15, 702, 100, 20),
        ]
        self.assertEqual(self.classify(fields, []), "overlapping_or_merged_component")

    def test_cause_counts_and_ids_are_preserved(self):
        document = PdfGeometry(path=Path("/dev/null"), pages=[page_with([])])
        classes = classify_fields([field("a", 0, "checkbox", 10, 10, 7, 7)], document)
        self.assertEqual(classes[0].field_id, "a")
        self.assertEqual(cause_counts(classes), {"checkbox_standalone_square": 1})


if __name__ == "__main__":
    unittest.main()
