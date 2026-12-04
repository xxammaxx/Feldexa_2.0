import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from recognition_optimizer.geometry.pdf_geometry import parse_trace, parse_text_layer

TRACE = """
<document>
<page number="1" mediabox="0 0 100 200">
<fill_path color=".85" transform="1 0 0 -1 0 200"><moveto x="10" y="150"/><lineto x="90" y="150"/><lineto x="90" y="160"/><lineto x="10" y="160"/></fill_path>
<stroke_path linewidth=".72" color="0" transform="1 0 0 -1 0 200"><moveto x="20" y="100"/><lineto x="30" y="100"/><lineto x="30" y="110"/><lineto x="20" y="110"/></stroke_path>
<ignore_text><g unicode="x" x="5" y="5"/></ignore_text>
</page>
</document>
"""

HTML = """<?xml version="1.0"?><html><body><doc>
<page width="100.0" height="200.0"><flow><block xMin="1" yMin="2" xMax="30" yMax="9">
<line xMin="1" yMin="2" xMax="30" yMax="9"><word xMin="1" yMin="2" xMax="12" yMax="9">Name</word>
<word xMin="14" yMin="2" xMax="30" yMax="9">Vorname</word></line></block></flow></page>
</doc></body></html>"""


class PdfGeometryTest(unittest.TestCase):
    def test_trace_display_coordinates_and_light_fill_drop(self):
        pages = parse_trace(TRACE)
        self.assertEqual(len(pages), 1)
        page = pages[0]
        self.assertEqual((page.width_pt, page.height_pt), (100.0, 200.0))
        self.assertEqual(len(page.rules), 2)  # light fill kept as shading evidence
        fill = [item for item in page.rules if item.kind == "fill"][0]
        self.assertTrue(fill.light)
        rule = [item for item in page.rules if item.kind == "stroke"][0]
        self.assertEqual(rule.kind, "stroke")
        # transform 1 0 0 -1 0 200 maps y=100..110 to display 90..100
        self.assertAlmostEqual(rule.y0, 90.0)
        self.assertAlmostEqual(rule.y1, 100.0)
        self.assertTrue(rule.is_square)

    def test_text_layer_words_are_page_scoped(self):
        pages = parse_text_layer(HTML)
        self.assertEqual(len(pages), 1)
        self.assertEqual([w.text for w in pages[0]], ["Name", "Vorname"])
        self.assertAlmostEqual(pages[0][1].x1, 30.0)


if __name__ == "__main__":
    unittest.main()
