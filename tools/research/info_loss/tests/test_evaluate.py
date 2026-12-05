import unittest

import numpy as np

from info_loss.evaluate import (
    destroyed_text_tokens,
    evaluate_variant_page,
    label_spans_inside_fields,
    summarise_variants,
)
from info_loss.model import PagePrimitives, Rect, TextLine, TextToken


def _digital_page():
    return PagePrimitives(
        page_index=0,
        width_pt=200,
        height_pt=200,
        rotation=0,
        source_kind="digital-pdf",
        text_lines=(
            TextLine("Name", Rect(10, 10, 40, 10), "pdf-text-layer"),
        ),
        tokens=(TextToken("Name", Rect(10, 10, 40, 10), "pdf-text-layer"),),
    )


def _ocr_page(text="Name"):
    return PagePrimitives(
        page_index=0,
        width_pt=200,
        height_pt=200,
        rotation=0,
        source_kind="raster",
        text_lines=(TextLine(text, Rect(10, 10, 40, 10), "ocr", confidence=0.9),),
        tokens=(TextToken(text, Rect(10, 10, 40, 10), "ocr", confidence=0.9),),
        raster_width_px=400,
        raster_height_px=400,
        dpi=144.0,
    )


GT_FIELDS = [
    {
        "id": "f1",
        "pageIndex": 0,
        "rect": {"xPt": 10, "yPt": 25, "widthPt": 40, "heightPt": 10},
        "label": "Name",
        "labels": [
            {
                "text": "Name",
                "rect": {"xPt": 10, "yPt": 10, "widthPt": 40, "heightPt": 10},
                "spans": [
                    {
                        "text": "Name",
                        "rect": {"xPt": 10, "yPt": 10, "widthPt": 40, "heightPt": 10},
                    }
                ],
            }
        ],
    }
]


class EvaluateTest(unittest.TestCase):
    def test_label_recovery_and_inside_field(self):
        page = evaluate_variant_page(_digital_page(), _ocr_page(), GT_FIELDS, [])
        self.assertEqual(page["exactWordRecall"], 1.0)
        self.assertEqual(page["labelsRecovered"], 1)
        inside = label_spans_inside_fields(
            GT_FIELDS,
            [{"id": "d1", "rect": {"x": 8, "y": 8, "width": 60, "height": 40}}],
        )
        self.assertEqual(len(inside), 1)
        self.assertEqual(inside[0]["detectedFieldId"], "d1")

    def test_mask_destruction_is_measured_from_ink(self):
        before = np.full((200, 200), 255, dtype=np.uint8)
        before[20:40, 20:100] = 0
        after = before.copy()
        after[20:40, 20:100] = 255
        rows = destroyed_text_tokens(
            _digital_page(),
            before,
            after,
            144.0,
            detector_fields=[{"id": "d1", "rect": {"x": 5, "y": 5, "width": 80, "height": 40}}],
        )
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["inkRetention"], 0.0)
        self.assertEqual(rows[0]["detectedFieldId"], "d1")

    def test_summary_weights_by_reference_words(self):
        first = evaluate_variant_page(_digital_page(), _ocr_page(), GT_FIELDS, [])
        second = dict(first)
        second["referenceWords"] = 0
        summary = summarise_variants({"orig": [first, second]})
        self.assertEqual(summary["orig"]["pages"], 2)


if __name__ == "__main__":
    unittest.main()
