#!/usr/bin/env python3
"""Host regression tests for the additive T403 extended metrics.

The scorer keeps its original keys, values and verdict. These tests cover the
new `extendedMetrics` block only:

* per-page and per-class label/type breakdown including an empty page,
* per-page checkbox TP/FN/FP and the zero-GT case,
* per-leg position/IoU incl. a missing reference suggestion,
* p50/p95 latency, memory and correction-effort reporting (RUN and NOT_RUN),
* the OCR line-pairing classification (matched/split/merged/gap/extra) next
  to the unchanged CER, and
* deterministic output bytes for the same input.

Every case goes through the real scorer with a synthetic PDF text layer, so it
uses the same code path as the qualification report.

Run:
  python3 -m unittest tools/metrics/test_wohngeld_extended_metrics.py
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


def write_pdf(path, lines):
    """Writes a one-page Helvetica PDF; ``lines`` are (x, baseline, text)."""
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


def box(x, y, width, height):
    return {"x": x, "y": y, "width": width, "height": height}


def base_run(suggestions=None, pages=None, ocr_lines=None, **extra):
    run = {
        "evidenceClass": "EMULATOR",
        "fixtureSha256": SOURCE_SHA,
        "source": {"sourceSha256": SOURCE_SHA},
        "content": {
            "pages": pages
            if pages is not None
            else [
                {"index": index, "analysis": "complete"} for index in range(8)
            ],
            "suggestions": suggestions or [],
        },
        "ocrControl": {"pageIndex": 0, "lines": ocr_lines or []},
        "export": {
            "pageCount": 8,
            "verification": {},
            "artifactSha256": None,
        },
        "filledTypes": [],
    }
    run.update(extra)
    return run


def suggestion(suggestion_id, label, proposed_type, rect, page_index=0):
    return {
        "id": suggestion_id,
        "pageIndex": page_index,
        "rect": rect,
        "proposedType": proposed_type,
        "labelText": label,
        "evidence": {"ocrUsed": False},
    }


class WohngeldExtendedMetricsTest(unittest.TestCase):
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

    def score(self, run, pdf_lines, checkbox_gt=None):
        pdf = self.directory / "form.pdf"
        write_pdf(pdf, pdf_lines)
        run_path = self.directory / "run.json"
        run_path.write_text(json.dumps(run, ensure_ascii=False), encoding="utf-8")
        gt_path = self.directory / "checkbox-gt.json"
        gt_path.write_text(
            json.dumps(checkbox_gt or [], ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        report = self.directory / "report.json"
        result = subprocess.run(
            [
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
            ],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        # Synthetic runs are deliberately incomplete for the gates, so the
        # verdict is FAIL (exit 1); the report must still be written.
        self.assertIn(result.returncode, (0, 1), result.stderr)
        self.assertTrue(report.exists(), result.stderr)
        return report.read_bytes()

    def score_json(self, run, pdf_lines, checkbox_gt=None):
        return json.loads(self.score(run, pdf_lines, checkbox_gt))

    def test_empty_page_and_zero_ground_truth(self):
        report = self.score_json(
            base_run(),
            [(72, 700, "Formular")],
        )
        extended = report["extendedMetrics"]
        self.assertEqual(extended["schemaVersion"], 1)
        pages = extended["breakdown"]["pages"]
        self.assertEqual(len(pages), 8)
        for page in pages:
            self.assertEqual(page["suggestions"], 0)
            self.assertEqual(page["labeled"], 0)
            self.assertEqual(page["labels"]["accuracy"], 0)
            self.assertEqual(page["labels"]["coverage"], 0)
            self.assertEqual(page["types"]["strong"], 0)
            self.assertEqual(page["types"]["mismatchRate"], 0)
            self.assertEqual(
                page["checkboxes"],
                {
                    "groundTruth": 0,
                    "tp": 0,
                    "fn": 0,
                    "fp": 0,
                    "recall": 0,
                    "precision": 0,
                },
            )
        self.assertEqual(extended["breakdown"]["classes"], [])
        self.assertEqual(
            extended["positions"]["legs"],
            [],
        )
        self.assertEqual(extended["positions"]["summary"]["legs"], 0)
        self.assertEqual(extended["positions"]["summary"]["meanIou"], 0)
        self.assertEqual(extended["timing"]["analysisMs"]["status"], "NOT_RUN")
        self.assertEqual(
            extended["timing"]["analysisMs"]["missingInput"],
            "content.pages[].timing.analysisMs",
        )
        self.assertEqual(extended["timing"]["exportMs"]["status"], "NOT_RUN")
        self.assertEqual(extended["memory"]["status"], "NOT_RUN")
        self.assertEqual(extended["correctionEffort"]["status"], "NOT_RUN")
        self.assertEqual(
            extended["ocrPairing"],
            {
                "gtLines": 1,
                "ocrLines": 0,
                "matched": 0,
                "split": 0,
                "merged": 0,
                "mixed": 0,
                "gapGtLines": 1,
                "extraOcrLines": 0,
            },
        )

    def test_breakdown_positions_and_checkbox_counts(self):
        pdf_lines = [
            (72, 700, "Miete"),
            (72, 676, "Geburtsdatum,"),
            (72, 652, "ja"),
            (72, 628, "Notiz"),
            (72, 604, "Unbekannt"),
            (72, 580, "Hoehe"),
            (72, 556, "Anders"),
        ]
        suggestions = [
            suggestion("s0", "Miete", "number", box(72, 82, 200, 16)),
            suggestion("s1", "Geburtsdatum,", "text", box(72, 106, 200, 16)),
            suggestion("s2", "ja", "checkbox", box(72, 130, 200, 16)),
            suggestion("s3", None, "multiline", box(72, 154, 200, 16)),
            suggestion("s4", "Unbekannt", "text", box(72, 178, 200, 16)),
            suggestion("s5", "Hoehe", "text", box(72, 202, 200, 16)),
            suggestion("s6", "Miete", "text", box(72, 226, 200, 16)),
            suggestion("s7", None, "checkbox", box(550, 400, 10, 10)),
        ]
        run = base_run(suggestions=suggestions)
        run["textLeg"] = {
            "pageIndex": 0,
            "rect": box(72, 82, 200, 16),
            "label": "Miete",
            "value": "x",
        }
        run["dateLeg"] = {
            "pageIndex": 0,
            "rect": box(72, 106, 200, 16),
            "label": "Geburtsdatum,",
            "value": "01.01.2000",
        }
        run["numberLeg"] = {
            "pageIndex": 5,
            "rect": box(72, 400, 200, 16),
            "label": "Hoehe",
            "value": "1",
        }
        run["checkboxLeg"] = {
            "pageIndex": 0,
            "rect": box(72, 130, 200, 16),
            "label": "ja",
            "checked": True,
        }
        checkbox_gt = [
            {"page": 1, "bbox": [72, 130, 272, 146]},
            {"page": 1, "bbox": [500, 300, 508, 308]},
        ]
        first = self.score(run, pdf_lines, checkbox_gt)
        second = self.score(run, pdf_lines, checkbox_gt)
        self.assertEqual(first, second, "extended output is not deterministic")
        report = json.loads(first)
        extended = report["extendedMetrics"]

        # Per-page row: 8 suggestions on page 1, the remaining pages are empty.
        page_one = extended["breakdown"]["pages"][0]
        self.assertEqual(page_one["page"], 1)
        self.assertEqual(page_one["suggestions"], 8)
        self.assertEqual(page_one["labeled"], 6)
        self.assertEqual(page_one["labels"]["matched"], 5)
        self.assertEqual(page_one["labels"]["mismatched"], 1)
        self.assertEqual(page_one["labels"]["noSource"], 0)
        self.assertAlmostEqual(page_one["labels"]["coverage"], 6 / 8)
        self.assertAlmostEqual(page_one["labels"]["accuracy"], 5 / 6)
        self.assertEqual(page_one["types"]["strong"], 5)
        self.assertEqual(page_one["types"]["mismatches"], 3)
        self.assertAlmostEqual(page_one["types"]["mismatchRate"], 3 / 5)
        self.assertEqual(
            page_one["checkboxes"],
            {
                "groundTruth": 2,
                "tp": 1,
                "fn": 1,
                "fp": 1,
                "recall": 0.5,
                "precision": 0.5,
            },
        )
        for page in extended["breakdown"]["pages"][1:]:
            self.assertEqual(page["suggestions"], 0)
            self.assertEqual(page["checkboxes"]["groundTruth"], 0)

        classes = {
            row["class"]: row for row in extended["breakdown"]["classes"]
        }
        self.assertEqual(
            list(classes),
            ["text", "number", "checkbox", "multiline"],
        )
        self.assertEqual(classes["text"]["suggestions"], 4)
        self.assertEqual(classes["text"]["labels"]["matched"], 3)
        self.assertEqual(classes["text"]["labels"]["mismatched"], 1)
        self.assertAlmostEqual(classes["text"]["labels"]["accuracy"], 3 / 4)
        self.assertEqual(classes["text"]["types"]["strong"], 3)
        self.assertEqual(classes["text"]["types"]["mismatches"], 3)
        self.assertEqual(classes["number"]["labels"]["matched"], 1)
        self.assertEqual(classes["checkbox"]["suggestions"], 2)
        self.assertEqual(classes["checkbox"]["labels"]["matched"], 1)
        self.assertEqual(classes["multiline"]["labeled"], 0)

        # The global block and the page/class rows must agree.
        self.assertEqual(
            sum(page["labels"]["matched"] for page in extended["breakdown"]["pages"]),
            report["labels"]["matched"],
        )
        self.assertEqual(
            sum(
                page["checkboxes"]["tp"]
                for page in extended["breakdown"]["pages"]
            ),
            report["checkboxes"]["tp"],
        )

        positions = {leg["leg"]: leg for leg in extended["positions"]["legs"]}
        self.assertEqual(
            set(positions), {"textLeg", "dateLeg", "numberLeg", "checkboxLeg"}
        )
        self.assertEqual(positions["textLeg"]["referenceId"], "s0")
        self.assertEqual(positions["textLeg"]["iou"], 1)
        self.assertTrue(positions["textLeg"]["matched"])
        self.assertEqual(positions["dateLeg"]["referenceId"], "s1")
        self.assertTrue(positions["dateLeg"]["matched"])
        self.assertIsNone(positions["numberLeg"]["referenceId"])
        self.assertEqual(positions["numberLeg"]["iou"], 0)
        self.assertFalse(positions["numberLeg"]["matched"])
        self.assertEqual(positions["checkboxLeg"]["reference"], "checkbox-gt-v2")
        self.assertEqual(positions["checkboxLeg"]["referenceIndex"], 0)
        self.assertEqual(positions["checkboxLeg"]["iou"], 1)
        self.assertTrue(positions["checkboxLeg"]["matched"])
        self.assertEqual(extended["positions"]["summary"]["legs"], 4)
        self.assertEqual(extended["positions"]["summary"]["matched"], 3)
        self.assertAlmostEqual(extended["positions"]["summary"]["meanIou"], 0.75)

    def test_latency_memory_and_correction_effort(self):
        pages = [
            {
                "index": index,
                "analysis": "complete",
                **(
                    {"timing": {"analysisMs": value}}
                    if index < 4
                    else {}
                ),
            }
            for index, value in enumerate([10, 20, 30, 40])
        ] + [
            {"index": index, "analysis": "complete"} for index in range(4, 8)
        ]
        run = base_run(
            pages=pages,
            memory={"peakBytes": 123456},
            correctionEffort={
                "fieldsTouched": 3,
                "charactersEdited": 17,
                "seconds": 2.5,
            },
        )
        run["export"]["timing"] = {"pageMs": [10, 20, 30], "totalMs": 999}
        extended = self.score_json(run, [(72, 700, "Formular")])[
            "extendedMetrics"
        ]
        analysis = extended["timing"]["analysisMs"]
        self.assertEqual(analysis["status"], "RUN")
        self.assertEqual(analysis["samples"], 4)
        self.assertEqual(analysis["p50Ms"], 25)
        self.assertEqual(analysis["p95Ms"], 38.5)
        self.assertEqual(analysis["minMs"], 10)
        self.assertEqual(analysis["maxMs"], 40)
        export = extended["timing"]["exportMs"]
        self.assertEqual(export["status"], "RUN")
        self.assertEqual(export["samples"], 3)
        self.assertEqual(export["p50Ms"], 20)
        self.assertEqual(export["p95Ms"], 29)
        self.assertEqual(extended["memory"], {
            "status": "RUN",
            "peakBytes": 123456,
            "missingInput": None,
        })
        self.assertEqual(extended["correctionEffort"], {
            "status": "RUN",
            "fieldsTouched": 3,
            "charactersEdited": 17,
            "seconds": 2.5,
            "missingInput": None,
        })

    def test_ocr_pairing_reports_merged_gap_and_extra(self):
        # Two text-layer columns on one row plus one below; one OCR line
        # covers both columns, one GT line has no OCR, one OCR line has no GT.
        report = self.score_json(
            base_run(
                ocr_lines=[
                    {
                        "rect": box(70, 82, 300, 16),
                        "text": "alpha beta gamma delta",
                    },
                    {"rect": box(500, 82, 100, 16), "text": "extra"},
                ]
            ),
            [(72, 700, "alpha beta"), (300, 700, "gamma delta"), (72, 660, "delta")],
        )
        self.assertEqual(
            report["extendedMetrics"]["ocrPairing"],
            {
                "gtLines": 3,
                "ocrLines": 2,
                "matched": 0,
                "split": 0,
                "merged": 1,
                "mixed": 0,
                "gapGtLines": 1,
                "extraOcrLines": 1,
            },
        )
        # The CER still treats the merged columns as one alignment unit and
        # charges the unrelated OCR line as an insertion.
        self.assertEqual(report["ocrControl"]["substitutions"], 0)
        self.assertEqual(report["ocrControl"]["deletions"], len("delta"))
        self.assertEqual(report["ocrControl"]["insertions"], len("extra"))

    def test_ocr_pairing_reports_split(self):
        report = self.score_json(
            base_run(
                ocr_lines=[
                    {"rect": box(70, 82, 25, 16), "text": "alpha"},
                    {"rect": box(95, 82, 25, 16), "text": "beta"},
                ]
            ),
            [(72, 700, "alpha beta")],
        )
        self.assertEqual(
            report["extendedMetrics"]["ocrPairing"],
            {
                "gtLines": 1,
                "ocrLines": 2,
                "matched": 0,
                "split": 1,
                "merged": 0,
                "mixed": 0,
                "gapGtLines": 0,
                "extraOcrLines": 0,
            },
        )
        self.assertEqual(report["ocrControl"]["cer"], 0)


if __name__ == "__main__":
    unittest.main()
