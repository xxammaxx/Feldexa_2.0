#!/usr/bin/env python3
"""Host regression tests for the T403 vector checkbox ground-truth extractor.

The baseline extractor kept a closed .72 pt square only when its *single*
nearest text line contained one of 26 hard-coded option words. Real printed
option labels such as "Rente", "Hauptmieter(in)" and "Kosten für Heizung und
Warmwasser" are not in that list, so 49 real squares were silently dropped
from the ground truth. The extractor now accepts any thin, closed, near-square
vector path in an option/answer row with credible printed text nearby and
rejects decorative shapes, unlabelled squares and duplicate trace paths.

The synthetic cases exercise the pure trace/text path. The optional
integration case runs the real PDF extractor when `T403_WOHNGELD_PDF` points
at the form and must reproduce the verified 202-square v2 ground truth
(sha256 01cd134d...). No PDF is committed.

Run:
  python3 -m unittest tools/metrics/test_pdf_vector_boxes.py
  T403_WOHNGELD_PDF=/path/Wohngeldantrag.pdf \
    python3 -m unittest tools/metrics/test_pdf_vector_boxes.py
"""
import hashlib
import importlib.util
import json
import os
import pathlib
import shutil
import unittest
import xml.etree.ElementTree as ET

MODULE_PATH = pathlib.Path(__file__).with_name("pdf_vector_boxes.py")
SPEC = importlib.util.spec_from_file_location("pdf_vector_boxes", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
pdf_vector_boxes = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(pdf_vector_boxes)

V2_SHA256 = "01cd134d0628cee159b2e6ec1ea8e15536c5f1a5bdd628343f5d30f4c5642b86"
V2_SQUARES = 202


def stroke_square(
    x: float,
    y: float,
    width: float,
    height: float,
    *,
    linewidth: str = ".72",
    closed: bool = True,
    tag: str = "stroke_path",
) -> str:
    corners = [(x, y), (x + width, y), (x + width, y + height), (x, y + height)]
    path = "".join(f'<lineto x="{cx}" y="{cy}"/>' for cx, cy in corners[1:])
    close = "<closepath/>" if closed else ""
    return (
        f'<{tag} linewidth="{linewidth}" transform="1 0 0 1 0 0">'
        f'<moveto x="{corners[0][0]}" y="{corners[0][1]}"/>{path}{close}'
        f"</{tag}>"
    )


def trace(*pages: tuple[int, str]) -> ET.Element:
    body = "".join(
        f'<page number="{number}">{content}</page>' for number, content in pages
    )
    return ET.fromstring(f"<document>{body}</document>")


def text_line(text: str, x0: float, y0: float, x1: float, y1: float) -> str:
    return (
        f'<line xMin="{x0}" yMin="{y0}" xMax="{x1}" yMax="{y1}">'
        f"<word>{text}</word></line>"
    )


def text_layer(*pages: tuple[int, str]) -> dict:
    body = "".join(
        f'<page width="612" height="792">{content}</page>'
        for _number, content in pages
    )
    root = ET.fromstring(
        f'<html xmlns="http://www.w3.org/1999/xhtml"><body>{body}</body></html>'
    )
    return pdf_vector_boxes._text_lines_from_root(root)


def labeled_square(
    x: float,
    y: float,
    label: str,
    *,
    gap: float = 3.0,
    width: float = 8.0,
    height: float = 8.0,
    linewidth: str = ".72",
    text_x: float | None = None,
) -> tuple[str, str]:
    text_x0 = x + width + gap if text_x is None else text_x
    return (
        stroke_square(x, y, width, height, linewidth=linewidth),
        text_line(label, text_x0, y, text_x0 + 120, y + height),
    )


class VectorCheckboxExtractorTest(unittest.TestCase):
    def extract(self, pages: list[tuple[int, list[tuple[str, str]]]]):
        trace_pages = []
        text_pages = []
        for number, entries in pages:
            trace_pages.append((number, "".join(shapes for shapes, _ in entries)))
            text_pages.append((number, "".join(text for _, text in entries)))
        return pdf_vector_boxes._extract_from_trace(
            trace(*trace_pages), text_layer(*sorted(text_pages))
        )

    def test_free_form_option_labels_keep_their_square(self):
        labels = [
            "Rente",
            "Hauptmieter(in)",
            "Kosten für Heizung und Warmwasser",
            "in Kurzzeitpflege",
            "Immobilien, Grundbesitz (auch im Ausland)",
        ]
        entries = [
            labeled_square(63.0, 100.0 + 30.0 * index, label)
            for index, label in enumerate(labels)
        ]
        boxes = self.extract([(1, entries)])
        self.assertEqual(len(boxes), len(labels))

    def test_decorative_shapes_are_not_option_squares(self):
        entries = [
            # A filled square is a glyph, not a printed tick box.
            (
                stroke_square(63.0, 100.0, 8.0, 8.0, tag="fill_path"),
                text_line("Zier", 74.0, 100.0, 120.0, 108.0),
            ),
            # A thick frame is a table/decoration border.
            (
                stroke_square(63.0, 130.0, 8.0, 8.0, linewidth="1.5"),
                text_line("Rahmen", 74.0, 130.0, 120.0, 138.0),
            ),
            # A large square is a layout frame.
            (
                stroke_square(63.0, 160.0, 24.0, 24.0),
                text_line("Fläche", 90.0, 160.0, 140.0, 184.0),
            ),
            # A rectangle is not a tick box.
            (
                stroke_square(63.0, 200.0, 4.0, 6.0),
                text_line("Kasten", 70.0, 200.0, 120.0, 206.0),
            ),
            # An open path is not a closed square.
            (
                stroke_square(63.0, 230.0, 8.0, 8.0, closed=False),
                text_line("Offen", 74.0, 230.0, 120.0, 238.0),
            ),
        ]
        self.assertEqual(self.extract([(1, entries)]), [])

    def test_square_requires_credible_text_context(self):
        entries = [
            # Just inside the 40 pt row distance.
            labeled_square(63.0, 100.0, "Rente", gap=39.0),
            # Just outside the 40 pt row distance.
            labeled_square(63.0, 140.0, "Rente", gap=41.0),
            # Decoration next to a bullet or a bare number has no label.
            (
                stroke_square(63.0, 180.0, 8.0, 8.0),
                text_line("•", 74.0, 180.0, 80.0, 188.0),
            ),
            (
                stroke_square(63.0, 210.0, 8.0, 8.0),
                text_line("12", 74.0, 210.0, 90.0, 218.0),
            ),
        ]
        boxes = self.extract([(1, entries)])
        self.assertEqual(len(boxes), 1)
        self.assertEqual(boxes[0]["bbox"], [63.0, 100.0, 71.0, 108.0])

    def test_duplicate_trace_squares_are_emitted_once(self):
        shape, text = labeled_square(63.0, 100.0, "Rente")
        near_duplicate, _ = labeled_square(63.1, 100.0, "Rente")
        boxes = self.extract([(1, [(shape + near_duplicate, text)])])
        self.assertEqual(len(boxes), 1)

    def test_squares_are_sorted_by_page_and_position(self):
        entries_page_2 = [labeled_square(200.0, 100.0, "nein")]
        entries_page_1 = [
            labeled_square(200.0, 100.0, "nein"),
            labeled_square(63.0, 100.0, "ja"),
        ]
        boxes = self.extract([(2, entries_page_2), (1, entries_page_1)])
        self.assertEqual(
            [(box["page"], box["bbox"][0]) for box in boxes],
            [(1, 63.0), (1, 200.0), (2, 200.0)],
        )

    @unittest.skipUnless(
        os.environ.get("T403_WOHNGELD_PDF")
        and shutil.which("mutool")
        and shutil.which("pdftotext"),
        "set T403_WOHNGELD_PDF plus mutool/pdftotext for the PDF regression",
    )
    def test_real_form_reproduces_verified_v2_ground_truth(self):
        boxes = pdf_vector_boxes.extract(
            pathlib.Path(os.environ["T403_WOHNGELD_PDF"])
        )
        rendered = json.dumps(boxes, indent=1, ensure_ascii=False) + "\n"
        self.assertEqual(len(boxes), V2_SQUARES)
        self.assertEqual(
            hashlib.sha256(rendered.encode("utf-8")).hexdigest(), V2_SHA256
        )


if __name__ == "__main__":
    unittest.main()
