#!/usr/bin/env python3
"""Tests for the independent FEX-DE ground-truth extractor.

Pure-geometry tests run everywhere. The end-to-end cases build small synthetic
AcroForm PDFs in a temporary directory (no corpus PDF, no personal data) to
exercise rotation, hidden/reset/zero-size/radio handling, label geometry,
deterministic bytes, schema validation and duplicate rectangles. The Wohngeld
reconciliation runs only when the host-local corpus is present and skips with a
clear reason otherwise.

Run:
  python3 -m unittest tools/corpus/fex-de/test_ground_truth.py
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import tempfile
import unittest
import xml.etree.ElementTree as ElementTree
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
MODULE_PATH = SCRIPT_DIR / "extract_ground_truth.py"
SPEC = importlib.util.spec_from_file_location("extract_ground_truth", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
gt = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(gt)

SCHEMA_PATH = SCRIPT_DIR / "gt_schema.json"
GT_ROOT = (
    SCRIPT_DIR.parents[2]
    / "specs"
    / "001-scanned-form-workflow"
    / "reports"
    / "artifacts"
    / "2026-12-04-fex-de-gt"
)
CHECKBOX_GT_V2 = (
    SCRIPT_DIR.parents[2]
    / "specs"
    / "001-scanned-form-workflow"
    / "reports"
    / "artifacts"
    / "2026-12-03-t403-gt-v2"
    / "checkbox-gt-v2-corrected.json"
)
CHECKBOX_GT_V2_SHA256 = "01cd134d0628cee159b2e6ec1ea8e15536c5f1a5bdd628343f5d30f4c5642b86"


def _corpus_root() -> Path | None:
    candidates = []
    env = os.environ.get("FEX_DE_CORPUS_DIR")
    if env:
        candidates.append(Path(env))
    candidates.append(SCRIPT_DIR.parents[2].parent.parent / "corpus" / "fex-de")
    candidates.append(SCRIPT_DIR.parents[2].parent / "corpus" / "fex-de")
    for candidate in candidates:
        if (candidate / "wohngeld" / "wohngeld-bayern-mietzuschuss-antrag.pdf").is_file():
            return candidate
    return None


# --------------------------------------------------------------------------
# Synthetic AcroForm PDF builder
# --------------------------------------------------------------------------

def _pdf(objects: list[bytes], *, root: int = 1) -> bytes:
    out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n" % (len(objects) + 1)
    out += b"0000000000 65535 f \n"
    for offset in offsets:
        out += b"%010d 00000 n \n" % offset
    out += b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (
        len(objects) + 1,
        root,
        xref,
    )
    return bytes(out)


def _stream(content: bytes) -> bytes:
    return b"<< /Length %d >>\nstream\n" % len(content) + content + b"endstream"


def _text(x: int, y: int, text: str, size: int = 10) -> bytes:
    return ("BT /F1 %d Tf %d %d Td (%s) Tj ET" % (size, x, y, text)).encode("latin-1")


def build_fixture() -> bytes:
    page1 = b"\n".join(
        [
            _text(100, 718, "Familienname der antragstellenden Person:"),
            _text(115, 602, "ja"),
            _text(165, 602, "nein"),
            _text(115, 502, "ledig"),
            _text(165, 502, "verheiratet"),
            _text(300, 462, "Anschrift"),
            b"0.72 w",
            b"100 600 10 10 re S",
            b"300 382 200 60 re S",
        ]
    )
    page2 = _text(110, 700, "Rotierte Seite")
    widgets = [
        # 8: main text field with a printed label above
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /Rect [100 690 300 710] /F 4 /P 3 0 R >>",
        # 9: visible checkbox with a printed square and a right label
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /T (ja) /Rect [100 600 110 610] /F 4 /P 3 0 R >>",
        # 10: hidden checkbox
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /T (nein) /Rect [150 600 160 610] /F 2 /P 3 0 R >>",
        # 11: zero-size widget
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /T (leer) /Rect [200 600 200 600] /F 4 /P 3 0 R >>",
        # 12: reset pushbutton
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (reset) /Rect [300 600 380 620] /F 4 /A << /S /ResetForm >> /P 3 0 R >>",
        # 13: submit pushbutton
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (submit) /Rect [400 600 480 620] /F 4 /A << /S /SubmitForm >> /P 3 0 R >>",
        # 14/15: radio group with two widgets
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 49152 /T (familienstand) /Rect [100 500 110 510] /F 4 /P 3 0 R >>",
        b"<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 49152 /T (familienstand) /Rect [150 500 160 510] /F 4 /P 3 0 R >>",
        # 16: calculation helper without a label
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (summe) /Rect [100 400 200 420] /F 4 /AA << /C << /S /JavaScript /JS (event.value = 0;) >> >> /P 3 0 R >>",
        # 17: multiline field with a printed box
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (anschrift) /Ff 16777216 /Rect [300 382 500 442] /F 4 /P 3 0 R >>",
        # 18: field on the rotated page
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (rotated) /Rect [100 690 200 708] /F 4 /P 4 0 R >>",
        # 19: widget whose rectangle lies outside the page box
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (ausserhalb) /Rect [700 900 750 950] /F 4 /P 3 0 R >>",
    ]
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [8 0 R 9 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 15 0 R 16 0 R 17 0 R 18 0 R 19 0 R] /DA (/Helv 0 Tf 0 g) /DR << /Font << /Helv 5 0 R >> >> >> >>",
        b"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Rotate 0 /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R /Annots [8 0 R 9 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 15 0 R 16 0 R 17 0 R 19 0 R] >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R /Annots [18 0 R] >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
        _stream(page1),
        _stream(page2),
    ] + widgets
    return _pdf(objects)


def write_fixture(directory: Path) -> tuple[Path, Path]:
    pdf = directory / "synthetic-gt.pdf"
    pdf.write_bytes(build_fixture())
    digest = hashlib.sha256(pdf.read_bytes()).hexdigest()
    manifest = {
        "schemaVersion": "1.1.0",
        "corpusVersion": "synthetic-fixture",
        "entries": [
            {
                "id": "synthetic-gt-fixture",
                "family": "synthetic",
                "split": "development",
                "title": "Synthetic ground-truth fixture",
                "sha256": digest,
                "pageCount": 2,
                "localPath": "test/synthetic-gt.pdf",
                "templateLineage": "synthetic-gt-fixture",
            }
        ],
    }
    manifest_path = directory / "manifest.json"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    return pdf, manifest_path


def build_print_only_fixture() -> bytes:
    content = b"\n".join(
        [
            b"0.72 w",
            _text(61, 702, "ja"),
            _text(111, 702, "nein"),
            _text(161, 702, "divers"),
            b"50 700 9 9 re S",
            b"100 700 9 9 re S",
            b"150 700 9 9 re S",
        ]
    )
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        _stream(content),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    ]
    return _pdf(objects)


def write_print_only_fixture(directory: Path) -> tuple[Path, Path]:
    pdf = directory / "print-only.pdf"
    pdf.write_bytes(build_print_only_fixture())
    digest = hashlib.sha256(pdf.read_bytes()).hexdigest()
    manifest = {
        "schemaVersion": "1.1.0",
        "corpusVersion": "synthetic-print-only",
        "entries": [
            {
                "id": "synthetic-print-only",
                "family": "synthetic",
                "split": "validation",
                "title": "Synthetic print-only fixture",
                "sha256": digest,
                "pageCount": 1,
                "localPath": "test/print-only.pdf",
                "templateLineage": "synthetic-print-only",
            }
        ],
    }
    manifest_path = directory / "manifest.json"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    return pdf, manifest_path


class CoordinateTransformTests(unittest.TestCase):
    def test_rotation_zero(self) -> None:
        rect = gt.display_rect((100, 690, 200, 708), rotation=0, crop_box=(0, 0, 595, 842))
        self.assertEqual(rect, (100, 134, 200, 152))

    def test_rotation_ninety(self) -> None:
        rect = gt.display_rect((100, 690, 200, 708), rotation=90, crop_box=(0, 0, 595, 842))
        self.assertEqual(rect, (690, 100, 708, 200))

    def test_rotation_one_eighty(self) -> None:
        rect = gt.display_rect((100, 690, 200, 708), rotation=180, crop_box=(0, 0, 595, 842))
        self.assertEqual(rect, (395, 690, 495, 708))

    def test_rotation_two_seventy(self) -> None:
        rect = gt.display_rect((100, 690, 200, 708), rotation=270, crop_box=(0, 0, 595, 842))
        self.assertEqual(rect, (134, 395, 152, 495))

    def test_crop_box_offset(self) -> None:
        rect = gt.display_rect(
            (110, 700, 210, 718), rotation=0, crop_box=(10, 10, 605, 852)
        )
        self.assertEqual(rect, (100, 134, 200, 152))

    def test_negative_rect_is_normalised(self) -> None:
        rect = gt.display_rect((300, 720, 100, 690), rotation=0, crop_box=(0, 0, 595, 842))
        self.assertEqual(rect, (100, 122, 300, 152))


class StextSanitizerTests(unittest.TestCase):
    def test_hex_and_decimal_character_references_survive(self) -> None:
        raw = (
            b'<page><line text="Erh&#xf6;hung &#246; &#x1F600;">'
            b'<char c="&#xf6;"/><char c="&#246;"/></line></page>'
        )
        sanitized = gt.sanitize_stext_xml(raw)
        root = ElementTree.fromstring(sanitized)
        line = root.find("line")
        self.assertEqual(line.get("text"), "Erh\u00f6hung \u00f6 \U0001f600")
        chars = [char.get("c") for char in root.iter("char")]
        self.assertEqual(chars, ["\u00f6", "\u00f6"])

    def test_invalid_reference_becomes_space(self) -> None:
        sanitized = gt.sanitize_stext_xml(b'<char c="&#0;"/><char c="&#xD800;"/>')
        self.assertEqual(sanitized.count(b"&#"), 0)
        self.assertEqual(sanitized.count(b'c=" "'), 2)


class ClassificationTests(unittest.TestCase):
    def test_text(self) -> None:
        self.assertEqual(gt.classify_field({"fieldtype": "/Tx", "istext": True}, action=None), ("text", "text"))

    def test_multiline_text(self) -> None:
        self.assertEqual(
            gt.classify_field(
                {"fieldtype": "/Tx", "istext": True, "fieldflags": 1 << 24},
                action=None,
            ),
            ("multiline", "text"),
        )

    def test_checkbox_and_radio(self) -> None:
        self.assertEqual(
            gt.classify_field({"fieldtype": "/Btn", "ischeckbox": True}, action=None),
            ("checkbox", "checkbox"),
        )
        self.assertEqual(
            gt.classify_field({"fieldtype": "/Btn", "isradiobutton": True}, action=None),
            ("radio", "radio"),
        )

    def test_pushbutton(self) -> None:
        self.assertEqual(
            gt.classify_field({"fieldtype": "/Btn", "fieldflags": 65536}, action="reset"),
            (None, "pushbutton"),
        )

    def test_signature(self) -> None:
        self.assertEqual(gt.classify_field({"fieldtype": "/Sig"}, action=None), ("signature", "signature"))


class LabelGeometryTests(unittest.TestCase):
    def _run(self, text: str, rect: tuple[float, float, float, float], line: int = 0, size: float = 10.0) -> dict:
        return {"text": text, "rect": rect, "lineIndex": line, "fontSize": size}

    def test_left_label_preferred(self) -> None:
        runs = [self._run("Name:", (30, 100, 70, 110)), self._run("weit weg", (300, 400, 380, 410))]
        candidates = gt.label_candidates((80, 100, 200, 120), runs)
        chosen, trimmed, ambiguous = gt.choose_label(candidates, runs)
        self.assertEqual(chosen["text"], "Name:")
        self.assertEqual(chosen["relation"], "left")
        self.assertFalse(ambiguous)

    def test_checkbox_right_label(self) -> None:
        runs = [self._run("ja", (54, 101, 64, 108))]
        chosen, _, _ = gt.choose_label(gt.label_candidates((40, 100, 50, 110), runs), runs)
        self.assertEqual(chosen["text"], "ja")
        self.assertEqual(chosen["relation"], "right")

    def test_checkbox_same_row_option_beats_group_header(self) -> None:
        group = {
            "text": "8 Bitte kreuzen Sie die zutreffenden Angaben an.",
            "rect": (60, 70, 460, 79),
            "lineIndex": 0,
            "fontSize": 10.0,
        }
        option = {
            "text": "Verheiratet oder verpartnert, aber dauernd getrennt lebend",
            "rect": (75, 100, 470, 109),
            "lineIndex": 1,
            "fontSize": 10.0,
        }
        candidates = [
            ("group-header", group, 21.0, 0.63, 1.0, None),
            ("right", option, 6.0, 0.51, 1.0, None),
        ]
        chosen, trimmed, ambiguous = gt.choose_label(
            candidates, [group, option], prefer_same_row=True
        )
        self.assertEqual(chosen["relation"], "right")
        self.assertEqual(chosen["text"], option["text"])
        self.assertTrue(ambiguous, "the group header stays visible as a competitor")
        legacy, _, _ = gt.choose_label(
            candidates, [group, option], prefer_same_row=False
        )
        self.assertEqual(legacy["relation"], "group-header")

    def test_above_multiline_label(self) -> None:
        runs = [
            self._run("Anschrift", (80, 80, 140, 88), line=0),
            self._run("der antragstellenden", (80, 89, 180, 97), line=1),
        ]
        candidates = gt.label_candidates((80, 100, 200, 140), runs)
        chosen, _, _ = gt.choose_label(candidates, runs)
        self.assertEqual(chosen["text"], "Anschrift\nder antragstellenden")
        self.assertEqual(len(chosen["spans"]), 2)

    def test_reserved_tick_label_is_not_reused(self) -> None:
        runs = [self._run("weiblich", (260, 130, 290, 136))]
        candidates = gt.label_candidates((250, 100, 340, 120), runs)
        reserved = {(0, (260.0, 130.0, 290.0, 136.0))}
        chosen, trimmed, _ = gt.choose_label(candidates, runs, reserved=reserved)
        self.assertIsNone(chosen)
        self.assertEqual(trimmed, [])

    def test_distant_paragraph_is_not_a_label(self) -> None:
        runs = [self._run("Ein langer Erlaeuterungstext ohne Bezug", (80, 300, 400, 310))]
        candidates = gt.label_candidates((80, 100, 200, 120), runs)
        chosen, _, _ = gt.choose_label(candidates, runs)
        self.assertIsNone(chosen)

    def test_option_caption_belongs_to_its_own_square(self) -> None:
        runs = [
            self._run("weiblich", (469, 355, 496, 360), line=0),
            self._run("männlich", (506, 355, 536, 360), line=1),
        ]
        left = (460, 355, 467, 362)
        right = (497, 355, 503, 362)
        per_field = [
            gt.label_candidates(left, runs),
            gt.label_candidates(right, runs),
        ]
        # Without ownership the right square sees "weiblich" as a left
        # candidate and can capture its neighbour's caption.
        gt.claim_option_captions(["checkbox", "checkbox"], per_field)
        left_label, _, _ = gt.choose_label(
            per_field[0], runs, prefer_same_row=True
        )
        right_label, _, _ = gt.choose_label(
            per_field[1], runs, prefer_same_row=True
        )
        self.assertEqual(left_label["text"], "weiblich")
        self.assertEqual(right_label["text"], "männlich")
        self.assertEqual(right_label["relation"], "right")

    def test_radio_same_row_option_beats_question_header(self) -> None:
        question = {
            "text": "Familienstand",
            "rect": (300, 470, 380, 480),
            "lineIndex": 0,
            "fontSize": 10.0,
        }
        option = {
            "text": "nichteheliche Lebensgemeinschaft",
            "rect": (357, 494, 480, 502),
            "lineIndex": 1,
            "fontSize": 10.0,
        }
        widget = (343, 492, 353, 502)
        candidates = gt.label_candidates(widget, [question, option])
        chosen, _, ambiguous = gt.choose_label(
            candidates,
            [question, option],
            prefer_same_row=True,
        )
        self.assertEqual(chosen["text"], option["text"])
        self.assertEqual(chosen["relation"], "right")
        self.assertTrue(ambiguous)

    def test_text_column_header_prefers_top_of_block(self) -> None:
        runs = [
            self._run("Familienstand", (260, 68, 312, 74), line=0),
            self._run("(z. B. ledig, verheiratet)", (260, 76, 324, 82), line=1),
            self._run("Geschlecht", (260, 91, 302, 97), line=2),
        ]
        field = (256, 105, 340, 120)
        checkbox = (292, 121, 299, 128)
        text_candidates = gt.label_candidates(field, runs)
        option_candidates = gt.label_candidates(checkbox, runs)
        subheaders = gt.option_subheader_keys(
            ["text", "checkbox"],
            [text_candidates, option_candidates],
            [
                {"xPt": 256, "yPt": 105, "widthPt": 84, "heightPt": 15},
                {"xPt": 292, "yPt": 121, "widthPt": 7, "heightPt": 7},
            ],
        )
        self.assertIn(gt._run_key(runs[2]), subheaders)
        headers = [
            candidate
            for candidate in text_candidates
            if candidate[0] in ("above", "group-header")
        ]
        anchor = min(headers, key=lambda candidate: candidate[2])
        block = gt.contiguous_header_block(headers, anchor)
        self.assertEqual(
            [candidate[1]["text"] for candidate in block],
            ["Familienstand", "(z. B. ledig, verheiratet)", "Geschlecht"],
        )
        stacked = [
            candidate
            for candidate in block
            if gt._run_key(candidate[1]) not in subheaders
        ]
        chosen, _, _ = gt.choose_label(
            stacked, runs, topmost_header=True
        )
        self.assertTrue(chosen["text"].startswith("Familienstand"))
        self.assertNotIn("Geschlecht", chosen["text"])

    def test_hyphenated_header_joins_continuation(self) -> None:
        runs = [
            self._run("Staatsange\u00ad", (346, 68, 387, 75), line=0),
            self._run("hörigkeit", (353, 77, 390, 84), line=1),
        ]
        field = (342, 143, 395, 180)
        candidates = gt.label_candidates(field, runs)
        chosen, _, _ = gt.choose_label(candidates, runs)
        self.assertEqual(chosen["text"], "Staatsange\u00ad\nhörigkeit")
        self.assertEqual(len(chosen["spans"]), 2)

    def test_spaced_dash_is_not_a_hyphenation_cue(self) -> None:
        runs = [
            self._run("Antrag auf Wohngeld -", (60, 68, 300, 75), line=0),
            self._run("Mietzuschuss", (60, 90, 200, 97), line=1),
        ]
        field = (60, 80, 400, 88)
        candidates = gt.label_candidates(field, runs)
        chosen, _, _ = gt.choose_label(candidates, runs)
        self.assertEqual(chosen["text"], "Antrag auf Wohngeld -")

    def test_right_row_caption_accepted_when_field_has_none(self) -> None:
        widget = (444.41, 258.75, 452.09, 266.43)
        runs = [self._run("Asylbewerberleistung", (461.1, 259.8, 540, 266), line=0)]
        strict = gt.label_candidates(widget, runs)
        self.assertFalse(
            any(candidate[0] == "right" for candidate in strict),
            "the default same-row radius must not accept a 9 pt gap",
        )
        relaxed = gt.label_candidates(widget, runs, row_caption_radius=24.0)
        chosen, _, _ = gt.choose_label(
            [candidate for candidate in relaxed if candidate[0] == "right"],
            runs,
            prefer_same_row=True,
        )
        self.assertEqual(chosen["text"], "Asylbewerberleistung")
        self.assertEqual(chosen["relation"], "right")

    def test_ambiguous_symmetric_labels(self) -> None:
        runs = [
            self._run("links", (22, 101, 66, 109), line=0),
            self._run("rechts", (204, 101, 244, 109), line=1),
        ]
        candidates = gt.label_candidates((70, 100, 200, 110), runs)
        chosen, trimmed, ambiguous = gt.choose_label(candidates, runs)
        self.assertIsNotNone(chosen)
        self.assertTrue(ambiguous)
        self.assertGreaterEqual(len(trimmed), 2)


class PrintedBoxTests(unittest.TestCase):
    def test_t403_rule_and_dedup(self) -> None:
        shapes = [
            {"kind": "stroke-rect", "rect": (10, 10, 19, 19), "lineWidth": 0.72},
            {"kind": "stroke-rect", "rect": (10, 10, 19, 19), "lineWidth": 0.72},
            {"kind": "stroke-rect", "rect": (40, 10, 60, 30), "lineWidth": 0.72},
            {"kind": "stroke-rect", "rect": (80, 10, 89, 19), "lineWidth": 1.0},
        ]
        squares = gt.printed_checkbox_squares(shapes)
        self.assertEqual(len(squares), 1)
        self.assertEqual(squares[0]["rect"], (10, 10, 19, 19))


class SyntheticFixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.directory = tempfile.TemporaryDirectory(prefix="fex-de-gt-test-")
        cls.root = Path(cls.directory.name)
        cls.pdf, cls.manifest = write_fixture(cls.root)
        cls.document = gt.extract_document(cls.pdf, cls.manifest)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.directory.cleanup()

    def test_schema_validation(self) -> None:
        gt.validate_document(self.document)
        self.assertEqual(self.document["schemaVersion"], "1.1.0")
        binding = self.document["source"]["sourceBinding"]
        self.assertEqual(
            binding["sourcePdfSha256"], self.document["form"]["sha256"]
        )
        gt.require_source_binding(self.document, self.document["form"]["sha256"])
        with self.assertRaises(gt.SourceBindingError):
            gt.require_source_binding(self.document, "0" * 64)
        self.assertIn("determinismScope", self.document["source"])

    def test_rotation_end_to_end(self) -> None:
        rotated = [field for field in self.document["fields"] if field["fieldName"] == "rotated"]
        self.assertEqual(len(rotated), 1)
        rect = rotated[0]["rect"]
        self.assertEqual(
            (rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"]),
            (690.0, 100.0, 18.0, 100.0),
        )
        page = self.document["pages"][1]
        self.assertEqual(page["rotation"], 90)
        self.assertEqual((page["widthPt"], page["heightPt"]), (842.0, 595.0))

    def test_hidden_reset_zero_and_calculation_are_excluded(self) -> None:
        reasons = {}
        for item in self.document["excludedWidgets"]:
            reasons.setdefault(item["excludeReason"], []).append(item["fieldName"])
        self.assertIn("nein", reasons["hidden"])
        self.assertIn("leer", reasons["zero-size"])
        self.assertIn("reset", reasons["pushbutton"])
        self.assertIn("submit", reasons["pushbutton"])
        self.assertIn("summe", reasons["calculation-helper"])
        self.assertIn("ausserhalb", reasons["out-of-page"])
        names = {field["fieldName"] for field in self.document["fields"]}
        for excluded in ("nein", "leer", "reset", "submit", "summe", "ausserhalb"):
            self.assertNotIn(excluded, names)

    def test_types_and_radio_group(self) -> None:
        by_name = {}
        for field in self.document["fields"]:
            by_name.setdefault(field["fieldName"], []).append(field)
        self.assertEqual(by_name["name"][0]["type"], "text")
        self.assertEqual(by_name["ja"][0]["type"], "checkbox")
        self.assertEqual(len(by_name["familienstand"]), 2)
        self.assertTrue(all(field["type"] == "radio" for field in by_name["familienstand"]))
        self.assertTrue(all(field["group"] == "familienstand" for field in by_name["familienstand"]))
        self.assertEqual(by_name["anschrift"][0]["type"], "multiline")

    def test_labels_and_verification(self) -> None:
        by_name = {field["fieldName"]: field for field in self.document["fields"] if field["fieldName"] != "familienstand"}
        self.assertEqual(by_name["name"]["label"], "Familienname der antragstellenden Person:")
        self.assertEqual(by_name["name"]["verification"], "widget-rect+text-confirmed")
        self.assertEqual(by_name["name"]["labelVerification"], "text-confirmed")
        self.assertEqual(by_name["ja"]["label"], "ja")
        self.assertEqual(by_name["ja"]["verification"], "widget-rect+vector-confirmed")
        self.assertEqual(by_name["anschrift"]["label"], "Anschrift")
        self.assertEqual(by_name["anschrift"]["verification"], "widget-rect+vector-confirmed")

    def test_no_duplicate_rectangles(self) -> None:
        seen = set()
        for field in self.document["fields"]:
            rect = field["rect"]
            key = (
                field["pageIndex"],
                rect["xPt"],
                rect["yPt"],
                rect["widthPt"],
                rect["heightPt"],
            )
            self.assertNotIn(key, seen)
            seen.add(key)

    def test_deterministic_bytes(self) -> None:
        first = gt.dump(gt.extract_document(self.pdf, self.manifest))
        second = gt.dump(gt.extract_document(self.pdf, self.manifest))
        self.assertEqual(first, second)
        self.assertEqual(hashlib.sha256(first).hexdigest(), hashlib.sha256(second).hexdigest())


class PrintOnlyFixtureTests(unittest.TestCase):
    def test_vector_only_checkboxes(self) -> None:
        with tempfile.TemporaryDirectory(prefix="fex-de-gt-print-") as name:
            root = Path(name)
            pdf, manifest = write_print_only_fixture(root)
            document = gt.extract_document(pdf, manifest)
        self.assertEqual(len(document["fields"]), 3)
        self.assertEqual(document["counts"]["verification"]["vector-only"], 3)
        self.assertEqual(document["counts"]["types"], {"checkbox": 3})
        for field in document["fields"]:
            self.assertTrue(field["labelRequired"])
            self.assertEqual(field["labelRequiredBasis"], "print-only-vector")
            self.assertEqual(field["verification"], "vector-only")
            self.assertIsNotNone(field["vectorEvidence"])
        labels = sorted(field["label"] for field in document["fields"])
        self.assertEqual(labels, ["divers", "ja", "nein"])


class SchemaFileTests(unittest.TestCase):
    def test_schema_is_valid_json_and_versioned(self) -> None:
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
        self.assertEqual(schema["$schema"], "https://json-schema.org/draft/2020-12/schema")
        self.assertEqual(schema["properties"]["schemaVersion"]["const"], "1.1.0")
        self.assertIn("rect", schema["$defs"])
        self.assertEqual(
            set(schema["properties"]["fields"]["items"]["$ref"].split("/")[-1:]),
            {"field"},
        )

    def test_committed_artifacts_validate(self) -> None:
        if not GT_ROOT.is_dir():
            self.skipTest(f"committed ground truth not present at {GT_ROOT}")
        documents = []
        for path in sorted(GT_ROOT.glob("*/*.json")):
            document = json.loads(path.read_text(encoding="utf-8"))
            gt.validate_document(document)
            documents.append(document)
        self.assertGreaterEqual(len(documents), 6)
        splits = {document["form"]["split"] for document in documents}
        self.assertEqual(splits, {"development", "validation", "holdout"})
        for document in documents:
            if document["form"]["split"] == "holdout":
                self.assertTrue(document["form"]["holdoutSealed"])
        manifest = json.loads((GT_ROOT / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["totals"]["forms"], len(documents))
        self.assertEqual(
            manifest["totals"]["fields"],
            sum(document["counts"]["paperFieldCount"] for document in documents),
        )


class ArtifactHygieneTests(unittest.TestCase):
    """The committed ground truth is metadata only: no PDF, no product run."""

    def test_no_pdf_or_product_run_is_embedded(self) -> None:
        if not GT_ROOT.is_dir():
            self.skipTest(f"committed ground truth not present at {GT_ROOT}")
        files = [path for path in GT_ROOT.rglob("*") if path.is_file()]
        self.assertTrue(files)
        for path in files:
            self.assertNotEqual(path.suffix.lower(), ".pdf", path)
        text = "\n".join(
            path.read_text(encoding="utf-8") for path in files if path.suffix == ".json"
        )
        for token in ("productRun", "recognitionResult", "predictions", "runId"):
            self.assertNotIn(token, text)
        for pattern in (
            r"[\w.+-]+@[\w-]+\.[\w.-]+",
            r"\b[A-Z]{2}\d{2}(?:\s?\d{4}){3,}\b",
            r"\+\d{2}[\d /-]{8,}",
        ):
            self.assertEqual(re.findall(pattern, text), [])

    def test_local_paths_stay_corpus_relative(self) -> None:
        if not GT_ROOT.is_dir():
            self.skipTest(f"committed ground truth not present at {GT_ROOT}")
        for path in sorted(GT_ROOT.glob("*/*.json")):
            document = json.loads(path.read_text(encoding="utf-8"))
            local_path = document["form"]["localPath"]
            self.assertFalse(local_path.startswith("/"), local_path)
            self.assertNotIn("..", local_path.split("/"))


class ArtifactManifestGuardTests(unittest.TestCase):
    def test_split_directory_mismatch_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory(prefix="fex-de-gt-manifest-") as name:
            root = Path(name)
            pdf, manifest = write_fixture(root)
            document = gt.extract_document(pdf, manifest)
            self.assertEqual(document["form"]["split"], "development")
            wrong = root / "holdout" / "synthetic-gt-fixture.json"
            wrong.parent.mkdir()
            wrong.write_bytes(gt.dump(document))
            with self.assertRaises(gt.ExtractionError):
                gt.build_artifact_manifest(root)
            wrong.unlink()
            right = root / "development" / "synthetic-gt-fixture.json"
            right.parent.mkdir()
            right.write_bytes(gt.dump(document))
            artifact_manifest = gt.build_artifact_manifest(root)
            self.assertEqual(len(artifact_manifest["forms"]), 1)
            self.assertEqual(
                artifact_manifest["forms"][0]["path"],
                "development/synthetic-gt-fixture.json",
            )


class CommittedContractTests(unittest.TestCase):
    """Contract checks on the six committed GT documents (P2 closure)."""

    @classmethod
    def setUpClass(cls) -> None:
        if not GT_ROOT.is_dir():
            raise unittest.SkipTest(f"committed ground truth not present at {GT_ROOT}")
        cls.documents = {
            path.relative_to(GT_ROOT).as_posix(): json.loads(path.read_text(encoding="utf-8"))
            for path in sorted(GT_ROOT.glob("*/*.json"))
        }

    def test_source_binding_is_exact_for_every_form(self) -> None:
        for name, document in self.documents.items():
            binding = document["source"]["sourceBinding"]
            self.assertEqual(binding["kind"], "exact-source-pdf-sha256", name)
            self.assertEqual(binding["sourcePdfSha256"], document["form"]["sha256"], name)
            self.assertEqual(binding["correspondence"], [], name)
            gt.require_source_binding(document, document["form"]["sha256"])
            with self.assertRaises(gt.SourceBindingError):
                gt.require_source_binding(
                    document, "57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463"
                )
            self.assertIn("determinismScope", document["source"], name)

    def test_label_verification_is_separate_from_geometry(self) -> None:
        totals = {"none": 0, "text-confirmed": 0, "ambiguous": 0}
        null_geometry = {"unverified": 0, "widget-rect+vector-confirmed": 0}
        for name, document in self.documents.items():
            counts = document["counts"]["labelVerification"]
            self.assertEqual(sum(counts.values()), len(document["fields"]), name)
            for key in totals:
                totals[key] += counts[key]
            for field in document["fields"]:
                if field["label"] is None:
                    self.assertEqual(field["labelVerification"], "none", field["id"])
                    null_geometry[field["verification"]] += 1
                else:
                    expected = "ambiguous" if field["labelAmbiguous"] else "text-confirmed"
                    self.assertEqual(field["labelVerification"], expected, field["id"])
        self.assertEqual(totals["none"], 63)
        self.assertEqual(null_geometry["unverified"], 16)
        self.assertEqual(null_geometry["widget-rect+vector-confirmed"], 47)
        self.assertEqual(totals["text-confirmed"] + totals["ambiguous"], 1003)

    def test_checkbox_same_row_option_over_group_header(self) -> None:
        offenders = []
        for name, document in self.documents.items():
            for field in document["fields"]:
                if field["type"] != "checkbox":
                    continue
                has_same_row = any(
                    candidate["relation"] in ("left", "right")
                    for candidate in field["labels"]
                )
                if has_same_row and field["labels"]:
                    if field["labels"][0]["relation"] == "group-header":
                        offenders.append(f"{name}:{field['id']}")
        self.assertEqual(offenders, [])

    def test_review_four_unflagged_checkbox_cases(self) -> None:
        document = self.documents["validation/rente-v0100-kontenklaerung.json"]
        expected = {
            "p03-check-002": "nein",
            "p04-check-002": "nein",
            "p04-check-021": "liegt nicht vor",
            "p06-check-007": "Personalausweis",
        }
        by_id = {field["id"]: field for field in document["fields"]}
        for field_id, label in expected.items():
            field = by_id[field_id]
            self.assertEqual(field["label"], label, field_id)
            self.assertEqual(field["labels"][0]["relation"], "left", field_id)
            self.assertTrue(field["labelAmbiguous"], field_id)
            self.assertEqual(field["labelVerification"], "ambiguous", field_id)

    def test_buergergeld_verheiratet_uses_option_text(self) -> None:
        document = self.documents["development/buergergeld-anlage-uh1.json"]
        field = next(
            item
            for item in document["fields"]
            if item["fieldName"] == "chbxUHBVerheiratet"
        )
        self.assertEqual(field["labels"][0]["relation"], "right")
        self.assertTrue(field["label"].startswith("Verheiratet oder verpartnert"))
        self.assertTrue(field["labelAmbiguous"])

    def test_artifact_manifest_totals_include_label_verification(self) -> None:
        manifest = json.loads((GT_ROOT / "manifest.json").read_text(encoding="utf-8"))
        totals = manifest["totals"]
        self.assertEqual(totals["labelVerification"]["none"], 63)
        self.assertEqual(
            sum(totals["labelVerification"].values()), totals["fields"]
        )
        self.assertEqual(
            totals["labelVerification"]["text-confirmed"]
            + totals["labelVerification"]["ambiguous"],
            totals["labelAssigned"],
        )


class WohngeldReconciliationTests(unittest.TestCase):
    """Reconcile the Wohngeld GT against the T403 checkbox GT v2 (202 squares)."""

    def test_checkbox_gt_v2_reconciliation(self) -> None:
        corpus = _corpus_root()
        if corpus is None:
            self.skipTest("host-local FEX-DE corpus is unavailable")
        artifact = GT_ROOT / "wohngeld" / "wohngeld-bayern-mietzuschuss.json"
        if not artifact.is_file():
            self.skipTest(f"committed Wohngeld GT is missing at {artifact}")
        if not CHECKBOX_GT_V2.is_file():
            self.skipTest(f"T403 checkbox GT v2 is missing at {CHECKBOX_GT_V2}")
        self.assertEqual(
            hashlib.sha256(CHECKBOX_GT_V2.read_bytes()).hexdigest(),
            CHECKBOX_GT_V2_SHA256,
        )
        document = json.loads(artifact.read_text(encoding="utf-8"))
        self.assertEqual(
            document["form"]["sha256"],
            "35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2",
        )
        widgets = [
            field for field in document["fields"] if field["type"] in ("checkbox", "radio")
        ]
        self.assertEqual(len(widgets), 202)
        self.assertEqual(sum(1 for field in widgets if field["type"] == "checkbox"), 188)
        self.assertEqual(sum(1 for field in widgets if field["type"] == "radio"), 14)

        squares = json.loads(CHECKBOX_GT_V2.read_text(encoding="utf-8"))
        self.assertEqual(len(squares), 202)
        by_page: dict[int, list[list[float]]] = {}
        for square in squares:
            by_page.setdefault(int(square["page"]) - 1, []).append(square["bbox"])
        pairs = []
        offsets = []
        for page_index, boxes in by_page.items():
            fields = [field for field in widgets if field["pageIndex"] == page_index]
            self.assertEqual(len(fields), len(boxes), f"page {page_index + 1}")
            costs = []
            for box_index, box in enumerate(boxes):
                box_center = ((box[0] + box[2]) / 2, (box[1] + box[3]) / 2)
                for field_index, field in enumerate(fields):
                    rect = field["rect"]
                    center = (
                        rect["xPt"] + rect["widthPt"] / 2,
                        rect["yPt"] + rect["heightPt"] / 2,
                    )
                    distance = ((box_center[0] - center[0]) ** 2 + (box_center[1] - center[1]) ** 2) ** 0.5
                    costs.append((distance, box_index, field_index))
            costs.sort()
            used_boxes: set[int] = set()
            used_fields: set[int] = set()
            while len(used_boxes) < len(boxes):
                distance, box_index, field_index = costs.pop(0)
                if box_index in used_boxes or field_index in used_fields:
                    continue
                used_boxes.add(box_index)
                used_fields.add(field_index)
                pairs.append((fields[field_index], boxes[box_index], distance))
                offsets.append(distance)
        self.assertEqual(len(pairs), 202)
        self.assertLessEqual(max(offsets), 30.0)
        self.assertGreaterEqual(sum(1 for value in offsets if value <= 3.0), 190)
        radio_offsets = [
            distance for field, _box, distance in pairs if field["type"] == "radio"
        ]
        self.assertEqual(len(radio_offsets), 14)
        self.assertLessEqual(max(radio_offsets), 30.0)
        # GT v2 was measured from a different download of the same form
        # (VERSIONING.md records sha256 57f4f3...); the corpus fixture has
        # sha256 35a760... but reconciles one-to-one on every page.
        self.assertNotEqual(
            document["form"]["sha256"],
            "57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463",
        )


if __name__ == "__main__":
    unittest.main()
