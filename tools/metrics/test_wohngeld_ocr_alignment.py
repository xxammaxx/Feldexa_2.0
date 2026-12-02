#!/usr/bin/env python3
"""Host regression test for the T403 Wohngeld OCR-control CER pairing.

The production ML Kit adapter returns line segments, while the PDF text layer
(`pdftotext -bbox-layout`) splits one visual row into one line per column or
cell. The scorer must align those two granularities by geometry before it
computes the character error rate; otherwise line segmentation is counted as
character deletions/insertions.

Cases:

* an OCR line spanning two text-layer lines must not count the covered line as
  a deletion,
* a real character error (`Heizurng` for `Heizung`) still costs its Levenshtein
  distance,
* a real deletion and a real insertion still count,
* horizontally unrelated columns must not be paired.

The synthetic PDF is written directly (no external PDF writer) and read back
through Poppler, exactly like the scorer reads the official form.

Run:
  python3 -m unittest tools/metrics/test_wohngeld_ocr_alignment.py
  python3 tools/metrics/test_wohngeld_ocr_alignment.py
"""
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools" / "metrics" / "wohngeld_qualification.dart"
DART = os.environ.get("DART") or shutil.which("dart")
PDFTOTEXT = os.environ.get("PDFTOTEXT") or shutil.which("pdftotext")

SOURCE_SHA = "a" * 64
PAGE_WIDTH = 612
PAGE_HEIGHT = 792


def write_pdf(path, lines):
    """Writes a one-page Helvetica PDF.

    ``lines`` holds ``(x, baseline_from_bottom, text)`` tuples. pdfTeX-style
    coordinates keep the text-layer geometry predictable for the test.
    """
    content = "".join(
        "BT /F1 10 Tf %g %g Td (%s) Tj ET\n"
        % (x, y, text.replace("\\", r"\\").replace("(", r"\(").replace(")", r"\)"))
        for x, y, text in lines
    ).encode("latin-1")
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        (
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] "
            b"/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>"
        )
        % (PAGE_WIDTH, PAGE_HEIGHT),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        b"<< /Length %d >>\nstream\n" % len(content) + content + b"endstream",
    ]
    output = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(output))
        output += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    xref = len(output)
    output += b"xref\n0 %d\n" % (len(objects) + 1)
    output += b"0000000000 65535 f \n"
    for offset in offsets:
        output += b"%010d 00000 n \n" % offset
    output += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (
        len(objects) + 1,
        xref,
    )
    path.write_bytes(bytes(output))


def build_run(ocr_lines):
    return {
        "evidenceClass": "EMULATOR",
        "fixtureSha256": SOURCE_SHA,
        "source": {"sourceSha256": SOURCE_SHA},
        "content": {
            "pages": [
                {"index": index, "analysis": "complete"} for index in range(8)
            ],
            "suggestions": [],
        },
        "ocrControl": {
            "pageIndex": 0,
            "lines": [
                {"rect": rect, "text": text} for rect, text in ocr_lines
            ],
        },
        "export": {
            "pageCount": 0,
            "verification": {},
            "artifactSha256": None,
        },
        "filledTypes": [],
    }


def box(x, y, width, height):
    return {"x": x, "y": y, "width": width, "height": height}


class WohngeldOcrAlignmentTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if DART is None:
            raise unittest.SkipTest("dart SDK is not available on PATH")
        if PDFTOTEXT is None:
            raise unittest.SkipTest("pdftotext is not available on PATH")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = pathlib.Path(self.temp.name)

    def score(self, pdf_lines, ocr_lines):
        pdf = self.directory / "form.pdf"
        write_pdf(pdf, pdf_lines)
        run = self.directory / "run.json"
        run.write_text(
            json.dumps(build_run(ocr_lines), ensure_ascii=False), encoding="utf-8"
        )
        checkbox_gt = self.directory / "checkbox-gt.json"
        checkbox_gt.write_text("[]\n", encoding="utf-8")
        report = self.directory / "report.json"
        result = subprocess.run(
            [
                DART,
                "run",
                str(TOOL),
                "--run",
                str(run),
                "--pdf",
                str(pdf),
                "--checkbox-gt",
                str(checkbox_gt),
                "--output",
                str(report),
            ],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        # The synthetic run is deliberately incomplete for every non-CER
        # metric, so the verdict is FAIL and the exit code is 1.
        self.assertIn(result.returncode, (0, 1), result.stderr)
        self.assertTrue(report.exists(), result.stderr)
        return json.loads(report.read_text(encoding="utf-8"))["ocrControl"]

    def test_ocr_line_spanning_two_text_layer_lines_is_not_a_deletion(self):
        # Two text-layer lines on one visual row (two columns). One ML Kit
        # line covers both. The old index pairing consumed one GT line and
        # charged the other as a deletion plus the merged text as insertion.
        ocr = self.score(
            [(72, 700, "alpha beta"), (300, 700, "gamma delta")],
            [(box(70, 82, 300, 16), "alpha beta gamma delta")],
        )
        self.assertEqual(ocr["lines"], 1)
        self.assertEqual(ocr["substitutions"], 0)
        self.assertEqual(ocr["deletions"], 0)
        self.assertEqual(ocr["insertions"], 0)
        self.assertEqual(ocr["cer"], 0)

    def test_real_character_error_keeps_its_edit_distance(self):
        ocr = self.score(
            [(72, 700, "Heizung")],
            [(box(70, 82, 150, 16), "Heizurng")],
        )
        edits = ocr["substitutions"] + ocr["deletions"] + ocr["insertions"]
        self.assertEqual(edits, 1)
        self.assertAlmostEqual(ocr["cer"], 1 / len("Heizung"))

    def test_real_deletion_and_insertion_still_count(self):
        ocr = self.score(
            [(72, 700, "Heizung"), (72, 660, "Pruefung")],
            [
                (box(70, 82, 150, 16), "Heizng"),
                (box(70, 122, 150, 16), "Pruefungx"),
            ],
        )
        self.assertEqual(ocr["substitutions"], 0)
        self.assertEqual(ocr["deletions"], 1)
        self.assertEqual(ocr["insertions"], 1)
        self.assertAlmostEqual(ocr["cer"], 2 / (len("Heizung") + len("Pruefung")))

    def test_unrelated_columns_are_not_paired(self):
        ocr = self.score(
            [(72, 700, "alpha beta"), (300, 700, "gamma delta")],
            [(box(70, 82, 100, 16), "alpha beta")],
        )
        self.assertEqual(ocr["substitutions"], 0)
        self.assertEqual(ocr["deletions"], len("gamma delta"))
        self.assertEqual(ocr["insertions"], 0)
        self.assertAlmostEqual(
            ocr["cer"], len("gamma delta") / (len("alpha beta") + len("gamma delta"))
        )


if __name__ == "__main__":
    unittest.main()
