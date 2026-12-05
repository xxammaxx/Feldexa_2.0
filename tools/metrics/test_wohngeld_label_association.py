#!/usr/bin/env python3
"""Host regression tests for the T403 caption-block label association.

The legacy scorer compared a product label with the single Euclidean-nearest
PDF text line. On the Wohngeld form that line is often a value, a unit or
another option. The scorer now keeps every legacy match and adds a fallback
that selects the field's row/column caption block. These tests cover:

* a text field whose label is above but whose nearest line is a value on the
  right;
* a checkbox whose own option word is on the row but a neighbouring option is
  closer;
* a product label that is a wide group heading and a plain wrong label, both of
  which must stay mismatched;
* a checkbox whose same-row-right candidate is an 82-char wide heading or the
  numeric value token ``21``; both must stay mismatched because the right branch
  applies the wide-heading and non-option value filters;
* the ``--legacy-label-match`` flag, which must reproduce the old count.

The tests run the real scorer against synthetic one-page PDFs, using the same
helper functions as the existing extended-metrics tests.

Run:
  DART="$HOME/flutter/bin/dart" python3 -m unittest tools.metrics.test_wohngeld_label_association
"""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))

import test_wohngeld_extended_metrics as helpers  # noqa: E402

TOOL = pathlib.Path(
    os.environ.get("WOHNGELD_SCORER")
    or ROOT / "tools" / "metrics" / "wohngeld_qualification.dart"
)
DART = os.environ.get("DART") or shutil.which("dart")
PDFTOTEXT = os.environ.get("PDFTOTEXT") or shutil.which("pdftotext")

PAGE_HEIGHT = helpers.PAGE_HEIGHT
PAGE_WIDTH = helpers.PAGE_WIDTH


def pdf_line(x, top, text):
    """Converts a top-left text position to the PDF baseline used by write_pdf."""
    return (x, PAGE_HEIGHT - top - 7.2, text)


class WohngeldLabelAssociationTest(unittest.TestCase):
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

    def score(self, suggestions, pdf_lines, legacy=False):
        pdf = self.directory / "form.pdf"
        helpers.write_pdf(pdf, pdf_lines)
        run_path = self.directory / "run.json"
        run_path.write_text(
            json.dumps(helpers.base_run(suggestions=suggestions), ensure_ascii=False),
            encoding="utf-8",
        )
        gt_path = self.directory / "checkbox-gt.json"
        gt_path.write_text("[]\n", encoding="utf-8")
        report = self.directory / "report.json"
        command = [
            DART,
            "run",
            str(TOOL),
            "--run",
            str(run_path),
            "--pdf",
            str(pdf),
            "--checkbox-gt",
            str(gt_path),
            "--output",
            str(report),
        ]
        if legacy:
            command.append("--legacy-label-match")
        result = subprocess.run(
            command,
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        self.assertIn(result.returncode, (0, 1), result.stderr)
        self.assertTrue(report.exists(), result.stderr)
        return json.loads(report.read_text(encoding="utf-8"))

    def label_counts(self, report):
        labels = report["labels"]
        return labels["matched"], labels["mismatched"], labels["noSource"]

    def test_text_caption_above_beats_value_on_the_right(self):
        suggestions = [
            helpers.suggestion(
                "s0",
                "Geburtsdatum, Geburtsort",
                "date",
                helpers.box(72, 120, 178, 20),
            )
        ]
        lines = [
            pdf_line(72, 100, "Geburtsdatum, Geburtsort"),
            pdf_line(260, 120, "divers"),
        ]
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (1, 0, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 1, 0),
        )

    def test_checkbox_same_row_option_beats_closer_neighbour(self):
        suggestions = [
            helpers.suggestion(
                "s0",
                "richtig",
                "checkbox",
                helpers.box(100, 200, 9, 9),
            )
        ]
        lines = [
            pdf_line(60, 200, "falsch"),
            pdf_line(130, 200, "richtig"),
        ]
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (1, 0, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 1, 0),
        )

    def test_wrong_label_stays_mismatched(self):
        suggestions = [
            helpers.suggestion(
                "s0",
                "Anders",
                "text",
                helpers.box(72, 120, 178, 20),
            )
        ]
        lines = [
            pdf_line(72, 100, "Geburtsdatum, Geburtsort"),
            pdf_line(260, 120, "divers"),
        ]
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (0, 1, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 1, 0),
        )

    def test_wide_group_heading_is_not_a_caption(self):
        heading = "Wurde der Wohnraum mit oeffentlichen Mitteln gefoerdert?"
        suggestions = [
            helpers.suggestion(
                "s0",
                heading,
                "text",
                helpers.box(400, 300, 100, 20),
            )
        ]
        lines = [
            pdf_line(60, 305, heading),
            pdf_line(520, 305, "divers"),
        ]
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (0, 1, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 1, 0),
        )

    def test_checkbox_right_wide_heading_is_not_a_caption(self):
        heading = (
            "Wurde der Wohnraum mit oeffentlichen Mitteln gefoerdert und "
            "unterliegt deshalb der"
        )
        self.assertEqual(len(heading), 82)
        suggestions = [
            helpers.suggestion(
                "s0",
                heading,
                "checkbox",
                helpers.box(100, 300, 9, 9),
            )
        ]
        lines = [
            pdf_line(60, 300, "falsch"),
            pdf_line(130, 300, heading),
        ]
        # Without the wide-heading filter the fallback picks the 82-char
        # heading and false-accepts. With the filter it stays mismatched.
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (0, 1, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 1, 0),
        )

    def test_checkbox_right_numeric_token_is_not_a_caption(self):
        suggestions = [
            helpers.suggestion(
                "s0",
                "21",
                "checkbox",
                helpers.box(100, 400, 9, 9),
            )
        ]
        lines = [
            pdf_line(60, 400, "falsch"),
            pdf_line(130, 400, "21"),
        ]
        # Without the numeric-value filter the fallback picks "21" and
        # false-accepts. With the filter it stays mismatched.
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (0, 1, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 1, 0),
        )

    def test_legacy_flag_reproduces_the_old_count(self):
        suggestions = [
            helpers.suggestion(
                "s0",
                "Geburtsdatum, Geburtsort",
                "date",
                helpers.box(72, 120, 178, 20),
            ),
            helpers.suggestion(
                "s1",
                "richtig",
                "checkbox",
                helpers.box(100, 200, 9, 9),
            ),
        ]
        lines = [
            pdf_line(72, 100, "Geburtsdatum, Geburtsort"),
            pdf_line(260, 120, "divers"),
            pdf_line(60, 200, "falsch"),
            pdf_line(130, 200, "richtig"),
        ]
        self.assertEqual(self.label_counts(self.score(suggestions, lines)), (2, 0, 0))
        self.assertEqual(
            self.label_counts(self.score(suggestions, lines, legacy=True)),
            (0, 2, 0),
        )


if __name__ == "__main__":
    unittest.main()
