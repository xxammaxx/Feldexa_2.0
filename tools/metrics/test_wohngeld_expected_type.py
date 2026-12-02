#!/usr/bin/env python3
"""Host regression test for the T403 Wohngeld strong-type expectations.

The scorer derives a strong type expectation from a field label. A plain
substring search for ``miete``/``hoehe``/``zahl`` used to classify prose and
checkbox-option labels as numeric:

* the sentence "Wird sich ... die Zahl der Haushaltsmitglieder ..." (multiline),
* the option "Verletztengeld in Höhe" (checkbox),
* the option row "ja, verringern ... ja, erhöhen" (checkbox),
* "Hauptmieter(in)" and "Untermieter(in)" (checkbox).

Those labels contain ``Zahl``, ``Höhe`` or a compound with ``Miete`` but do not
ask for a number. A measurement instruction is different: the "Quadratmeter"
field is a real number input even though its label is a prose sentence.
Real value labels ("Miete", "Miete in Euro", "Höhe", "Höhe der (Brutto-)",
"Betrag in Höhe", "Zahlung", "Mietzahlung", "Zahl der Kinder",
"Anzahl der Kinder", "In welcher Höhe?") must keep their number expectation.
The test feeds a synthetic run and PDF text layer through the real scorer, so
it exercises the same code path as the qualification report.

Run:
  python3 -m unittest tools/metrics/test_wohngeld_expected_type.py
"""
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
TOOL = pathlib.Path(
    os.environ.get("WOHNGELD_SCORER")
    or ROOT / "tools" / "metrics" / "wohngeld_qualification.dart"
)
DART = os.environ.get("DART") or shutil.which("dart")
PDFTOTEXT = os.environ.get("PDFTOTEXT") or shutil.which("pdftotext")

SOURCE_SHA = "a" * 64
PAGE_WIDTH = 612
PAGE_HEIGHT = 792

# (id, label, product type): the product type is correct, only the expectation
# is wrong. These are the five false `number` expectations on the snapshot
# plus two non-number controls.
FALSE_EXPECTATIONS = [
    (
        "s_p1_0039",
        "Wird sich in den kommenden Monaten die Zahl der Haushaltsmitglieder "
        "auf Dauer",
        "multiline",
    ),
    ("s_p2_0013", "Verletztengeld in Höhe", "checkbox"),
    ("s_p4_0001", "ja, verringern Uja, erhöhen", "checkbox"),
    ("s_p5_0002", "Hauptmieter(in)", "checkbox"),
    ("s_p5_0003", "Untermieter(in)", "checkbox"),
]

CONTROLS = [
    # A checkbox option that contains the value noun as a genitive object.
    ("control_option_with_number_word", "Erhöhung der Miete", "checkbox"),
    # A short label without any number cue.
    ("control_non_number", "Heimbewohner(in)", "checkbox"),
]

# (id, label): must keep expecting `number`; the proposed type `text` is
# deliberately incompatible so the mismatch proves the expectation exists.
VALUE_LABELS = [
    ("value_miete", "Miete"),
    ("value_miete_euro", "Miete in Euro"),
    ("value_hoehe", "Höhe"),
    ("value_hoehe_brutto", "Höhe der (Brutto-)"),
    ("value_betrag_hoehe", "Betrag in Höhe"),
    ("value_zahlung", "Zahlung"),
    ("value_mietzahlung", "Mietzahlung"),
    ("value_mietzahlung_euro", "Mietzahlung in Euro"),
    ("value_zahl_der_kinder", "Zahl der Kinder"),
    ("value_anzahl_der_kinder", "Anzahl der Kinder"),
    ("value_in_welcher_hoehe", "In welcher Höhe?"),
    (
        "value_in_welcher_hoehe_kaltmiete",
        "In welcher Höhe? (geminderte Kaltmiete in Euro)",
    ),
    ("value_flaeche_m2", "Fläche in m²"),
    ("value_wohnflaeche_qm", "Wohnfläche in qm"),
    ("value_wohnflaeche", "Wohnfläche"),
    # The product type is text, but the field is the living-area input and the
    # label names its measurement unit; this is a real number expectation.
    (
        "s_p5_0010",
        "(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter "
        "der Räume an, die Sie gemietet haben.)",
    ),
]


def write_pdf(path, lines):
    """Writes a one-page Helvetica PDF.

    ``lines`` holds ``(x, baseline_from_bottom, text)`` tuples.
    """
    content = "".join(
        "BT /F1 10 Tf %g %g Td (%s) Tj ET\n"
        % (x, y, text.replace("\\", r"\\").replace("(", r"\(").replace(")", r"\)"))
        for x, y, text in lines
    ).encode("latin-1", "replace")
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


def build_run(suggestions):
    return {
        "evidenceClass": "EMULATOR",
        "fixtureSha256": SOURCE_SHA,
        "source": {"sourceSha256": SOURCE_SHA},
        "content": {
            "pages": [
                {"index": index, "analysis": "complete"} for index in range(8)
            ],
            "suggestions": [
                {
                    "id": suggestion_id,
                    "pageIndex": 0,
                    "rect": {"x": 72, "y": 100, "width": 220, "height": 16},
                    "proposedType": proposed_type,
                    "labelText": label,
                    "evidence": {"ocrUsed": False},
                }
                for suggestion_id, label, proposed_type in suggestions
            ],
        },
        "ocrControl": {"pageIndex": 0, "lines": []},
        "export": {
            "pageCount": 0,
            "verification": {},
            "artifactSha256": None,
        },
        "filledTypes": [],
    }


class WohngeldExpectedTypeTest(unittest.TestCase):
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

    def score(self, cases):
        pdf = self.directory / "form.pdf"
        write_pdf(
            pdf,
            [
                (72, 700 - 24 * index, label)
                for index, (_id, label, _type) in enumerate(cases)
            ],
        )
        run = self.directory / "run.json"
        run.write_text(
            json.dumps(build_run(cases), ensure_ascii=False), encoding="utf-8"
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
        # The synthetic run is deliberately incomplete for every other
        # metric, so the verdict is FAIL and the exit code is 1.
        self.assertIn(result.returncode, (0, 1), result.stderr)
        self.assertTrue(report.exists(), result.stderr)
        mismatches = json.loads(report.read_text(encoding="utf-8"))["types"][
            "mismatches"
        ]
        return {mismatch["id"]: mismatch for mismatch in mismatches}

    def test_prose_and_option_labels_are_not_numbers(self):
        mismatches = self.score(FALSE_EXPECTATIONS + CONTROLS)
        for suggestion_id, label, _type in FALSE_EXPECTATIONS + CONTROLS:
            with self.subTest(suggestion_id=suggestion_id, label=label):
                self.assertNotIn(suggestion_id, mismatches)

    def test_value_labels_keep_the_number_expectation(self):
        mismatches = self.score(
            [
                (suggestion_id, label, "text")
                for suggestion_id, label in VALUE_LABELS
            ]
        )
        for suggestion_id, label in VALUE_LABELS:
            with self.subTest(suggestion_id=suggestion_id, label=label):
                self.assertIn(suggestion_id, mismatches)
                self.assertEqual(mismatches[suggestion_id]["expected"], "number")


if __name__ == "__main__":
    unittest.main()
