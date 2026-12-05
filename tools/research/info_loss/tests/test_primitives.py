import unittest

from info_loss.pdf_primitives import (
    catalog_flags,
    parse_acroform_json,
    parse_content_operations,
    parse_pdf_evidence,
    parse_pdftotext_bbox,
    parse_qpdf_fonts,
    parse_qpdf_widgets,
    parse_stext_xml,
    parse_structure,
    parse_trace_xml,
)

STEXT = """<?xml version="1.0"?>
<document>
 <page id="page1" width="595.32" height="841.92">
  <block bbox="10 20 40 30">
   <line bbox="10 20 40 30" wmode="0" dir="1 0" flags="0" text="Name">
    <font name="Arial,Bold" size="9.96"/>
    <char c="N" quad="10 20 18 20 10 30 18 30" x="10" y="30" color="#000000"/>
    <char c="a" quad="18 20 26 20 18 30 26 30" x="18" y="30" color="#000000"/>
   </line>
  </block>
 </page>
</document>
"""

TRACE = """<?xml version="1.0"?>
<document>
 <page number="1" mediabox="0 0 595.32 841.92">
  <stroke_path linewidth=".72" color="0" transform="1 0 0 -1 0 841.92">
   <moveto x="10" y="10"/><lineto x="110" y="10"/><closepath/>
  </stroke_path>
  <fill_path color=".851" transform="1 0 0 -1 0 841.92">
   <moveto x="20" y="20"/><lineto x="30" y="20"/><lineto x="30" y="30"/>
   <lineto x="20" y="30"/><closepath/>
  </fill_path>
 </page>
</document>
"""

PDFTOTEXT = """<?xml version="1.0"?>
<html xmlns="http://www.w3.org/1999/xhtml">
 <body><doc><page width="595.32" height="841.92">
  <line xMin="10" yMin="20" xMax="40" yMax="30">
   <word xMin="10" yMin="20" xMax="18" yMax="30">Name</word>
   <word xMin="20" yMin="20" xMax="30" yMax="30">Ort</word>
  </line>
 </page></doc></body>
</html>
"""

ACROFORM = """{"acroform": {"fields": [
 {"fieldtype": "/Tx", "fullname": "name", "alternativename": "Name",
  "mappingname": "Name", "pageposfrom1": 1, "fieldflags": 0,
  "annotation": {"annotationflags": 4}}
]}}
"""


class PdfPrimitivesTest(unittest.TestCase):
    def test_stext_chars_and_baseline(self):
        page = parse_stext_xml(STEXT, 0)
        self.assertEqual(page.width_pt, 595.32)
        self.assertEqual(len(page.text_lines), 1)
        line = page.text_lines[0]
        self.assertEqual(line.text, "Name")
        self.assertEqual(line.font_name, "Arial,Bold")
        self.assertEqual(len(line.chars), 2)
        self.assertAlmostEqual(line.baseline_y, 30.0)

    def test_trace_paths_are_in_display_space(self):
        paths = parse_trace_xml(TRACE, 0)
        self.assertEqual(len(paths), 2)
        stroke = paths[0]
        self.assertEqual(stroke.kind, "stroke")
        self.assertAlmostEqual(stroke.rect.y, 831.92)
        self.assertAlmostEqual(stroke.line_width_pt, 0.72)
        self.assertTrue(stroke.closed)

    def test_pdftotext_boxes_and_tokens(self):
        pages = parse_pdftotext_bbox(PDFTOTEXT)
        self.assertEqual(len(pages), 1)
        self.assertEqual(pages[0].tokens[0].text, "Name")
        self.assertEqual(pages[0].tokens[0].rect.width, 8.0)
        self.assertEqual(pages[0].text_lines[0].text, "Name Ort")

    def test_acroform_tooltip_and_hierarchy(self):
        widgets = parse_acroform_json(ACROFORM)
        self.assertEqual(len(widgets), 1)
        self.assertEqual(widgets[0].tooltip, "Name")
        self.assertEqual(widgets[0].field_type, "/Tx")
        self.assertIsNone(widgets[0].rect)

    def test_catalog_flags(self):
        flags = catalog_flags(
            "<< /StructTreeRoot 1 0 R /MarkInfo << /Marked true >> "
            "/AcroForm 2 0 R /Lang (de) >>"
        )
        self.assertTrue(flags["has_tagged_structure"])
        self.assertTrue(flags["has_acroform"])
        self.assertFalse(flags["has_xfa"])
        self.assertEqual(flags["language"], "de")


if __name__ == "__main__":
    unittest.main()


QPDF_FULL = {
    "pages": [
        {"object": "10 0 R", "contents": ["20 0 R"], "pageposfrom1": 1},
        {"object": "11 0 R", "contents": ["21 0 R"], "pageposfrom1": 2},
    ],
    "qpdf": [
        {},
        {
            "obj:10 0 R": {"value": {"/Type": "/Page", "/CropBox": [0, 0, 595.32, 841.92],
                                     "/Contents": "20 0 R"}},
            "obj:11 0 R": {"value": {"/Type": "/Page", "/CropBox": [0, 0, 595.32, 841.92],
                                     "/Contents": "21 0 R"}},
            "obj:20 0 R": {"value": {"/Length": 1}},
            "obj:21 0 R": {"value": {"/Length": 1}},
            "obj:30 0 R": {"value": {
                "/Subtype": "/Widget", "/Type": "/Annot", "/FT": "/Tx",
                "/T": "u:Name", "/TU": "u:Ihr Name",
                "/Rect": [10, 800, 110, 820], "/P": "10 0 R",
            }},
            "obj:31 0 R": {"value": {
                "/Subtype": "/Widget", "/Type": "/Annot", "/Ff": 1,
                "/T": "u:Kind", "/Rect": [10, 700, 30, 720], "/P": "10 0 R",
                "/Parent": "32 0 R",
            }},
            "obj:32 0 R": {"value": {
                "/T": "u:Familie", "/TU": "u:Familie", "/FT": "/Btn", "/Ff": 49152,
            }},
            "obj:40 0 R": {"value": {
                "/Type": "/Font", "/Subtype": "/Type0", "/BaseFont": "/F1",
                "/W": [1, [500]], "/FontDescriptor": "41 0 R",
            }},
            "obj:41 0 R": {"value": {"/FontFile2": "42 0 R"}},
            "obj:50 0 R": {"value": {"/S": "/TD", "/P": "51 0 R"}},
            "obj:51 0 R": {"value": {"/S": "/Table", "/P": "52 0 R"}},
            "obj:52 0 R": {"value": {"/Type": "/StructTreeRoot", "/K": ["50 0 R"]}},
            "obj:53 0 R": {"value": {"/Type": "/Catalog", "/Lang": "u:de",
                                     "/MarkInfo": {"/Marked": True},
                                     "/StructTreeRoot": "52 0 R",
                                     "/AcroForm": "54 0 R"}},
            "trailer": {"value": {"/Root": "53 0 R", "/Size": 55}},
        },
    ],
}


class PdfEvidenceTest(unittest.TestCase):
    def test_widget_geometry_hierarchy_and_tooltip(self):
        import json
        widgets = parse_qpdf_widgets(json.dumps(QPDF_FULL))
        self.assertEqual(len(widgets), 2)
        name = [widget for widget in widgets if widget.field_name == "Name"][0]
        self.assertAlmostEqual(name.rect.y, 21.92)
        self.assertAlmostEqual(name.rect.height, 20.0)
        self.assertEqual(name.tooltip, "Ihr Name")
        kind = [widget for widget in widgets if widget.field_name == "Familie.Kind"][0]
        self.assertEqual(kind.parent_name, "32 0 R")
        self.assertEqual(kind.field_type, "/Btn")
        self.assertEqual(kind.tooltip, "Familie")

    def test_fonts_and_structure_inventory(self):
        import json
        fonts = parse_qpdf_fonts(json.dumps(QPDF_FULL))
        self.assertEqual(fonts["count"], 1)
        self.assertEqual(fonts["withWidths"], 1)
        self.assertEqual(fonts["embedded"], 1)
        structure = parse_structure(json.dumps(QPDF_FULL))
        self.assertEqual(structure["tags"]["/TD"], 1)
        self.assertEqual(structure["elementCount"], 2)

    def test_content_operator_counts(self):
        import json

        class Result:
            returncode = 0
            stderr = ""
            stdout = (
                "stream\n1.5 w\n[] 0 d\n[3 2] 1 d\n10 10 50 0 re\nS\n"
                "0.8 g\n12 12 4 4 re f*\n3 Tr\nBT ET\n/Artifact <</Type /Pagination>> BDC /MCID 7\nendstream"
            )

        content = parse_content_operations(_dummy_pdf(), json.dumps(QPDF_FULL), run=lambda *a, **k: Result())
        self.assertEqual(content["lineWidthsPt"], [1.5])
        self.assertEqual(content["pages"][0]["dashOperators"], 2)
        self.assertEqual(content["rectangles"], 2)
        self.assertEqual(content["pages"][0]["rectangles"], 1)
        self.assertEqual(content["pages"][0]["strokeOps"], 1)
        self.assertEqual(content["pages"][0]["fillOps"], 1)
        self.assertEqual(content["pages"][0]["renderModes"]["3"], 1)

    def test_evidence_catalog_and_missing_list(self):
        import json
        evidence = parse_pdf_evidence(
            _dummy_pdf(),
            qpdf_json_text=json.dumps(QPDF_FULL),
            run=lambda *args, **kwargs: type(
                "R", (), {"returncode": 0, "stdout": "stream\n0.5 w endstream", "stderr": ""}
            )(),
        )
        self.assertTrue(evidence["catalog"]["hasStructTreeRoot"])
        self.assertFalse(evidence["catalog"]["hasXfa"])
        self.assertEqual(evidence["catalog"]["language"], "de")
        self.assertTrue(evidence["missing"])


def _dummy_pdf():
    from pathlib import Path
    return Path("/nonexistent.pdf")
