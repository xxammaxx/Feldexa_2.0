#!/usr/bin/env python3
"""Tests for the FEX-DE reference extractor.

The unit cases exercise the pure trace/text parsers. The integration case runs
the real tools on the committed synthetic AcroForm fixture; no corpus PDF is
committed.

Run:
  python3 -m unittest tools/corpus/fex-de/test_extract_reference.py
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import shutil
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
EXTRACTOR_PATH = SCRIPT_DIR / "extract_reference.py"
SPEC = importlib.util.spec_from_file_location(
    "extract_reference", EXTRACTOR_PATH
)
assert SPEC is not None and SPEC.loader is not None
extractor = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(extractor)

FIXTURE = SCRIPT_DIR.parent / "synthetic" / "sf-acroform-001.pdf"


class PdfinfoAndValueTest(unittest.TestCase):
    def test_pdfinfo_fields(self) -> None:
        info = extractor._parse_pdfinfo(
            "Pages:           5\n"
            "Page size:       595.28 x 841.89 pts (A4)\n"
            "PDF version:     1.7\n"
            "Page rot:        0\n"
            "Encrypted:       no\n"
            "File size:       123456 bytes\n"
        )
        self.assertEqual(info["pageCount"], 5)
        self.assertEqual(info["widthPt"], 595.28)
        self.assertEqual(info["heightPt"], 841.89)
        self.assertEqual(info["pdfVersion"], "1.7")
        self.assertEqual(info["rotation"], 0)
        self.assertFalse(info["encrypted"])

    def test_blank_and_default_value_classification(self) -> None:
        cases = [
            ({"value": None}, None),
            ({"value": "u:"}, None),
            ({"value": "/Off"}, None),
            ({"value": "u:0"}, "unconfirmed-zero"),
            (
                {"value": "/Yes", "defaultvalue": "/Yes"},
                "checkbox-default",
            ),
            ({"value": "/Yes"}, "other"),
            (
                {
                    "value": "u:01.01.2020",
                    "defaultvalue": "u:01.01.2020",
                },
                "date-default",
            ),
            ({"value": "u:01.01.2020"}, "other"),
            ({"value": "u:123"}, "other"),
        ]
        for field, expected in cases:
            with self.subTest(field=field):
                self.assertEqual(
                    extractor.classify_field_value(field), expected
                )
        self.assertEqual(
            extractor.classify_field_value(
                {"value": "u:0"}, calculated_zero_verified=True
            ),
            "calculated-zero",
        )

    def test_contrast_ratio(self) -> None:
        self.assertEqual(
            extractor.contrast_ratio((0, 0, 0), (255, 255, 255)), 21.0
        )
        self.assertEqual(
            extractor.contrast_ratio((255, 255, 255), (0, 0, 0)), 21.0
        )
        self.assertEqual(
            extractor.contrast_ratio((255, 255, 255), (255, 255, 255)), 1.0
        )


class TraceParserTest(unittest.TestCase):
    TRACE = """<document>
<page number="1" mediabox="0 0 600 800">
<group bbox="0 0 600 800">
<fill_path colorspace="DeviceRGB" color="1 1 1" transform="1 0 0 1 0 0">
<moveto x="0" y="0"/><lineto x="600" y="0"/>
<lineto x="600" y="800"/><lineto x="0" y="800"/><closepath/>
</fill_path>
<stroke_path linewidth=".72" colorspace="DeviceGray" color="0"
 transform="1 0 0 1 10 10">
<moveto x="0" y="0"/><lineto x="100" y="0"/>
</stroke_path>
<stroke_path linewidth="1" colorspace="DeviceGray" color="0"
 transform="1 0 0 1 20 40">
<moveto x="0" y="0"/><lineto x="10" y="0"/>
<lineto x="10" y="10"/><lineto x="0" y="10"/><closepath/>
</stroke_path>
<fill_text colorspace="DeviceRGB" color="0 0 0"
 transform="1 0 0 1 0 0"><g unicode="x"/></fill_text>
</group>
</page>
</document>"""

    def test_vectors_backgrounds_lines_and_colors(self) -> None:
        parsed = extractor._parse_trace(self.TRACE)
        self.assertEqual(parsed["pageCount"], 1)
        self.assertEqual(parsed["rectCount"], 2)
        self.assertEqual(parsed["writingLineCount"], 1)
        self.assertEqual(parsed["groupCount"], 1)
        self.assertEqual(parsed["strokeWidths"], {"0.72": 1, "1": 1})
        self.assertEqual(parsed["vectorColors"]["#000000"], 2)
        self.assertEqual(parsed["vectorColors"]["#ffffff"], 1)
        self.assertEqual(parsed["textColors"]["#000000"], 1)
        page = parsed["pages"][0]
        self.assertEqual(page["widthPt"], 600.0)
        self.assertEqual(page["heightPt"], 800.0)
        self.assertEqual(len(page["backgrounds"]), 1)
        self.assertEqual(page["backgrounds"][0]["coverage"], 1.0)
        self.assertEqual(
            page["rects"][1]["bbox"], [20.0, 40.0, 30.0, 50.0]
        )

    def test_text_and_invalid_xml_are_sanitized(self) -> None:
        raw = (
            '<document><page number="1" mediabox="0 0 100 100">'
            '<metatext type="alt" txt="Kleiner Buchstabe "Kindergeld".">'
            '<stroke_path linewidth=".5" colorspace="DeviceGray" color="0" '
            'transform="1 0 0 1 0 0"><moveto x="0" y="0"/>'
            '<lineto x="50" y="0"/></stroke_path></metatext>'
            "</page></document>"
        ).encode("utf-8") + b"\n<!-- invalid \xc0 byte -->\n"
        parsed = extractor._parse_trace(raw.decode("utf-8", errors="replace"))
        self.assertEqual(parsed["writingLineCount"], 1)


class StextJsonTest(unittest.TestCase):
    def test_lines_fonts_and_whitespace_filter(self) -> None:
        payload = {
            "pages": [
                {
                    "blocks": [
                        {
                            "lines": [
                                {
                                    "bbox": {
                                        "x": 10,
                                        "y": 20,
                                        "w": 30,
                                        "h": 5,
                                    },
                                    "font": {"size": 10},
                                    "text": "Hallo",
                                },
                                {
                                    "bbox": {
                                        "x": 0,
                                        "y": 0,
                                        "w": 2,
                                        "h": 0,
                                    },
                                    "font": {"size": 8},
                                    "text": " ",
                                },
                            ]
                        }
                    ]
                }
            ]
        }
        parsed = extractor._parse_stext_json(
            json.dumps(payload).encode("utf-8")
        )
        self.assertEqual(parsed["pageCount"], 1)
        self.assertEqual(parsed["lineCount"], 1)
        self.assertEqual(parsed["fontSizes"], {"10": 1})
        self.assertEqual(parsed["pages"][0]["lines"], [[10.0, 20.0, 40.0, 25.0]])
        self.assertNotIn("Hallo", json.dumps(parsed))


@unittest.skipUnless(
    all(shutil.which(tool) for tool in ("pdfinfo", "qpdf", "mutool")),
    "pdfinfo, qpdf and mutool are required",
)
class ExtractorIntegrationTest(unittest.TestCase):
    def test_fixture_extraction_is_metadata_only(self) -> None:
        extraction = extractor.extract(FIXTURE, form_version="fixture-1")
        data = FIXTURE.read_bytes()
        self.assertEqual(
            extraction["pdf"]["sha256"], hashlib.sha256(data).hexdigest()
        )
        self.assertEqual(extraction["pdf"]["pageCount"], 1)
        self.assertEqual(extraction["pdf"]["pdfVersion"], "1.7")
        self.assertEqual(extraction["pdf"]["formVersion"], "fixture-1")
        acroform = extraction["acroForm"]
        self.assertEqual(acroform["fieldCount"], 1)
        self.assertEqual(acroform["fieldTypes"], {"/Tx": 1})
        self.assertEqual(acroform["filledFieldCount"], 1)
        self.assertEqual(acroform["filledValueKinds"], {"other": 1})
        widget = acroform["widgets"][0]
        self.assertEqual(widget["name"], "familienname")
        self.assertEqual(widget["type"], "/Tx")
        self.assertTrue(widget["hasValue"])
        self.assertNotIn("value", widget)
        self.assertNotIn("defaultValue", widget)

        text = extraction["text"]
        self.assertEqual(text["lineCount"], 4)
        self.assertEqual(set(text["fontSizes"]), {"8", "10", "14"})

        vectors = extraction["vectors"]
        self.assertEqual(vectors["pageCount"], 1)
        self.assertEqual(vectors["rectCount"], 0)
        self.assertGreaterEqual(vectors["writingLineCount"], 1)
        self.assertEqual(vectors["groupCount"], 0)

        colors = {item["color"]: item for item in extraction["contrast"]["colors"]}
        self.assertIn("#000000", colors)
        self.assertEqual(colors["#000000"]["contrastWhite"], 21.0)

        serialized = json.dumps(extraction, ensure_ascii=False)
        self.assertNotIn("Synthetisches", serialized)
        self.assertNotIn("Feldwert", serialized)
        self.assertNotIn("Familienname:", serialized)

    def test_manifest_association_by_checksum(self) -> None:
        digest = hashlib.sha256(FIXTURE.read_bytes()).hexdigest()
        with tempfile.TemporaryDirectory() as directory:
            manifest = Path(directory) / "manifest.json"
            manifest.write_text(
                json.dumps(
                    {
                        "entries": [
                            {
                                "id": "fixture",
                                "family": "wohngeld",
                                "split": "validation",
                                "templateLineage": "fixture-lineage",
                                "version": "fixture-1",
                                "sha256": digest,
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            extraction = extractor.extract(FIXTURE, manifest=manifest)
        corpus = extraction["pdf"]["corpus"]
        self.assertEqual(corpus["id"], "fixture")
        self.assertEqual(corpus["family"], "wohngeld")
        self.assertEqual(corpus["split"], "validation")
        self.assertEqual(extraction["pdf"]["formVersion"], "fixture-1")


if __name__ == "__main__":
    unittest.main(verbosity=2)
