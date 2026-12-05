import unittest

from info_loss.model import (
    DocumentPrimitives,
    PagePrimitives,
    PrimitiveError,
    Rect,
    TextLine,
    TextToken,
    Widget,
)


class ModelTest(unittest.TestCase):
    def test_rect_geometry(self):
        first = Rect(0, 0, 10, 10)
        second = Rect(5, 5, 10, 10)
        self.assertAlmostEqual(first.intersection_area(second), 25)
        self.assertAlmostEqual(first.overlap_fraction(second), 0.25)
        self.assertEqual(first.union(second), Rect(0, 0, 15, 15))

    def test_digital_page_rejects_ocr_text(self):
        with self.assertRaises(PrimitiveError):
            PagePrimitives(
                page_index=0,
                width_pt=595,
                height_pt=842,
                rotation=0,
                source_kind="digital-pdf",
                text_lines=(TextLine("Name", Rect(0, 0, 10, 10), "ocr"),),
            )

    def test_raster_page_rejects_pdf_evidence(self):
        with self.assertRaises(PrimitiveError):
            PagePrimitives(
                page_index=0,
                width_pt=595,
                height_pt=842,
                rotation=0,
                source_kind="raster",
                raster_width_px=100,
                raster_height_px=100,
                widgets=(Widget(0, "name", Rect(0, 0, 10, 10)),),
            )

    def test_document_page_count_must_match(self):
        page = PagePrimitives(
            page_index=0,
            width_pt=595,
            height_pt=842,
            rotation=0,
            source_kind="digital-pdf",
            text_lines=(TextLine("Name", Rect(0, 0, 10, 10), "pdf-text-layer"),),
            tokens=(TextToken("Name", Rect(0, 0, 10, 10), "pdf-text-layer"),),
        )
        with self.assertRaises(PrimitiveError):
            DocumentPrimitives("doc", None, 2, (page,))


if __name__ == "__main__":
    unittest.main()
