#!/usr/bin/env python3
"""Tests for the FEX-DE corpus prediction validation/merge helper.

Run:
  python3 -m unittest tools/corpus/fex-de/test_corpus_predictions.py
"""

from __future__ import annotations

import copy
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
MODULE_PATH = SCRIPT_DIR / "corpus_predictions.py"
SPEC = importlib.util.spec_from_file_location("corpus_predictions", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
predictions = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(predictions)

SHA_A = "a" * 64
SHA_B = "b" * 64


def _form(
    form_id: str,
    *,
    family: str = "wohngeld",
    split: str = "validation",
    sha256: str = SHA_A,
    size_bytes: int = 1000,
    page_count: int = 2,
) -> dict[str, Any]:
    return {
        "id": form_id,
        "family": family,
        "split": split,
        "displayName": f"{form_id}.pdf",
        "sha256": sha256,
        "sizeBytes": size_bytes,
        "pageCount": page_count,
        "sourcePath": f"/data/local/tmp/stage/{form_id}.pdf",
        "localPath": f"{family}/{form_id}.pdf",
    }


def _suggestion(
    suggestion_id: str,
    page_index: int = 0,
    *,
    label: str | None = "Name",
    field_type: str = "text",
    ocr_used: bool = True,
) -> dict[str, Any]:
    return {
        "id": suggestion_id,
        "pageIndex": page_index,
        "rect": {"x": 10.0, "y": 20.0, "width": 100.0, "height": 12.0},
        "proposedType": field_type,
        "confidence": 0.72,
        "labelText": label,
        "evidence": {"ocrUsed": ocr_used},
        "resolution": "unresolved",
    }


def _record(
    form: dict[str, Any],
    *,
    suggestions: list[dict[str, Any]] | None = None,
    page_states: list[str] | None = None,
) -> dict[str, Any]:
    page_count = form["pageCount"]
    states = page_states or ["complete"] * page_count
    if suggestions is None:
        suggestions = [_suggestion("s_p0_0001")]
    pages = [
        {
            "index": index,
            "analysis": states[index],
            "failure": None,
            "geometry": {"rotation": 0},
        }
        for index in range(page_count)
    ]
    return {
        "schemaVersion": 1,
        "kind": "fex-de-corpus-form-prediction",
        "task": "FEX-DE-CROSSFORM-HARNESS",
        "evidenceClass": "EMULATOR",
        "corpusVersion": "test-corpus-1",
        "generatedAtUtc": "2026-12-04T10:00:00Z",
        "engine": "mlkit-latin-bundled-v1",
        "runner": {"kind": "android-integration-test"},
        "form": {
            "id": form["id"],
            "family": form["family"],
            "split": form["split"],
            "displayName": form["displayName"],
            "selectionIndex": 0,
            "selectionCount": 1,
        },
        "source": {
            "documentId": "7d0f8b1c-3a2e-4f66-9c15-6b0e2d4a8f31",
            "sourceId": "8e1f9c2d-4b3f-4a77-8d26-7c1f0e3b9a42",
            "sha256": form["sha256"],
            "sizeBytes": form["sizeBytes"],
            "pageCount": page_count,
        },
        "content": {
            "pages": pages,
            "suggestions": suggestions,
            "fields": [],
            "fieldOrder": [],
            "values": {},
            "signatures": {},
            "verification": {},
            "templateOrigin": None,
            "unknownFields": {},
        },
        "ocrControl": {
            "pageIndex": 0,
            "dpi": 200,
            "pageWidthPt": 595.28,
            "pageHeightPt": 841.89,
            "source": "production-raster-port+production-mlkit-control",
            "lines": [
                {
                    "text": "Antrag auf Wohngeld",
                    "rect": {
                        "x": 1.0,
                        "y": 2.0,
                        "width": 100.0,
                        "height": 10.0,
                    },
                    "confidence": 0.9,
                }
            ],
        },
        "timing": {
            "importMs": 1000,
            "analysisMs": 20000,
            "productionAnalysisMs": 19000,
            "ocrControlMs": 500,
            "totalMs": 21500,
        },
        "memory": {
            "before": {"residentBytes": 100, "peakResidentBytes": 200},
            "after": {"residentBytes": 300, "peakResidentBytes": 400},
        },
    }


class _Fixture:
    def __init__(self) -> None:
        self.cleanup = tempfile.TemporaryDirectory()
        self.root = Path(self.cleanup.name)
        self.forms = [
            _form("form-a", page_count=2),
            _form(
                "form-b",
                family="bafoeg",
                split="development",
                sha256=SHA_B,
                size_bytes=2000,
                page_count=1,
            ),
        ]
        self.staged = {
            "schemaVersion": 1,
            "kind": "fex-de-corpus-staged-manifest",
            "corpusVersion": "test-corpus-1",
            "selection": {"splits": ["all"], "families": [], "ids": []},
            "deviceDirectory": "/data/local/tmp/stage",
            "forms": self.forms,
        }
        self.staged_path = self.root / "staged.json"
        self.staged_path.write_text(json.dumps(self.staged), encoding="utf-8")
        self.forms_dir = self.root / "forms"
        self.forms_dir.mkdir()
        self.write_record(0, _record(self.forms[0]))
        self.write_record(1, _record(self.forms[1]))
        self.predictions_path = self.root / "predictions.json"
        self.summary_path = self.root / "summary.json"

    def write_record(self, index: int, record: dict[str, Any]) -> None:
        path = self.forms_dir / f"{self.forms[index]['id']}.json"
        path.write_text(json.dumps(record), encoding="utf-8")

    def merge(self) -> dict[str, Any]:
        return predictions.merge(
            self.staged_path,
            self.forms_dir,
            predictions_path=self.predictions_path,
            summary_path=self.summary_path,
            device={"serial": "emulator-5554", "api": 35},
        )

    def close(self) -> None:
        self.cleanup.cleanup()


class MergeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.fixture = _Fixture()

    def tearDown(self) -> None:
        self.fixture.close()

    def test_valid_records_merge_into_predictions_and_summary(self) -> None:
        summary = self.fixture.merge()
        predictions_doc = json.loads(
            self.fixture.predictions_path.read_text(encoding="utf-8")
        )
        self.assertEqual(predictions_doc["kind"], "fex-de-corpus-predictions")
        self.assertTrue(predictions_doc["scoring"] is False)
        self.assertIsNone(predictions_doc["groundTruth"])
        self.assertEqual(
            [record["form"]["id"] for record in predictions_doc["forms"]],
            ["form-a", "form-b"],
        )
        self.assertEqual(predictions_doc["device"]["serial"], "emulator-5554")
        self.assertEqual(
            predictions_doc["forms"][0]["content"]["suggestions"][0][
                "labelText"
            ],
            "Name",
        )
        self.assertEqual(summary["totals"]["forms"], 2)
        self.assertEqual(summary["totals"]["pages"], 3)
        self.assertEqual(summary["totals"]["suggestions"], 2)
        self.assertEqual(summary["totals"]["labeled"], 2)
        self.assertEqual(summary["totals"]["ocrUsed"], 2)
        self.assertEqual(summary["totals"]["ocrControlLines"], 2)
        self.assertTrue(summary["scoring"] is False)
        self.assertIsNone(summary["groundTruth"])
        first = summary["forms"][0]
        self.assertEqual(first["pages"][0]["suggestionCount"], 1)
        self.assertEqual(first["pages"][1]["suggestionCount"], 0)
        self.assertEqual(first["typeCounts"], {"text": 1})
        self.assertEqual(summary["totals"]["timingMs"]["analysisMs"], 40000)

    def test_missing_form_file_fails(self) -> None:
        (self.fixture.forms_dir / "form-b.json").unlink()
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("missing", str(caught.exception))

    def test_extra_form_file_fails(self) -> None:
        (self.fixture.forms_dir / "form-z.json").write_text("{}", encoding="utf-8")
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("extra", str(caught.exception))

    def test_source_hash_mismatch_fails(self) -> None:
        record = _record(self.fixture.forms[0])
        record["source"]["sha256"] = "c" * 64
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("sha256", str(caught.exception))

    def test_source_page_count_mismatch_fails(self) -> None:
        record = _record(self.fixture.forms[0])
        record["source"]["pageCount"] = 3
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("pageCount", str(caught.exception))

    def test_incomplete_page_fails(self) -> None:
        record = _record(self.fixture.forms[0], page_states=["complete", "pending"])
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("analysis", str(caught.exception))

    def test_missing_ocr_control_fails(self) -> None:
        record = _record(self.fixture.forms[0])
        del record["ocrControl"]
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("ocrControl", str(caught.exception))

    def test_zero_line_ocr_control_is_recorded(self) -> None:
        record = _record(self.fixture.forms[0])
        record["ocrControl"]["lines"] = []
        self.fixture.write_record(0, record)
        summary = self.fixture.merge()
        self.assertEqual(summary["forms"][0]["ocrControl"]["lineCount"], 0)
        self.assertEqual(summary["totals"]["ocrControlLines"], 1)

    def test_wrong_evidence_class_fails(self) -> None:
        record = _record(self.fixture.forms[0])
        record["evidenceClass"] = "SIMULATED"
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("evidenceClass", str(caught.exception))

    def test_suggestion_without_label_key_fails(self) -> None:
        suggestion = _suggestion("s_p0_0001")
        del suggestion["labelText"]
        record = _record(self.fixture.forms[0], suggestions=[suggestion])
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("labelText", str(caught.exception))

    def test_content_page_list_mismatch_fails(self) -> None:
        record = _record(self.fixture.forms[0])
        record["content"]["pages"] = record["content"]["pages"][:1]
        self.fixture.write_record(0, record)
        with self.assertRaises(predictions.PredictionError) as caught:
            self.fixture.merge()
        self.assertIn("content.pages", str(caught.exception))

    def test_cli_returns_one_on_invalid_record(self) -> None:
        record = _record(self.fixture.forms[0])
        record["content"]["pages"] = []
        self.fixture.write_record(0, record)
        exit_code = predictions.main(
            [
                "--staged-manifest",
                str(self.fixture.staged_path),
                "--forms-dir",
                str(self.fixture.forms_dir),
                "--predictions",
                str(self.fixture.predictions_path),
                "--summary",
                str(self.fixture.summary_path),
            ]
        )
        self.assertEqual(exit_code, 1)

    def test_cli_returns_zero_on_success(self) -> None:
        exit_code = predictions.main(
            [
                "--staged-manifest",
                str(self.fixture.staged_path),
                "--forms-dir",
                str(self.fixture.forms_dir),
                "--predictions",
                str(self.fixture.predictions_path),
                "--summary",
                str(self.fixture.summary_path),
            ]
        )
        self.assertEqual(exit_code, 0)
        self.assertTrue(self.fixture.predictions_path.is_file())
        self.assertTrue(self.fixture.summary_path.is_file())


class SummaryTests(unittest.TestCase):
    def test_type_counts_and_label_rates(self) -> None:
        form = _form("form-a", page_count=2)
        record = _record(
            form,
            suggestions=[
                _suggestion("s_p0_0001", label="Name"),
                _suggestion(
                    "s_p0_0002", label=None, field_type="date", ocr_used=False
                ),
                _suggestion(
                    "s_p1_0001",
                    page_index=1,
                    label="Betrag",
                    field_type="number",
                ),
            ],
        )
        entry = predictions.summarise_form(record)
        self.assertEqual(entry["suggestionCount"], 3)
        self.assertEqual(entry["labeledCount"], 2)
        self.assertEqual(entry["ocrUsedCount"], 2)
        self.assertEqual(
            entry["typeCounts"], {"date": 1, "number": 1, "text": 1}
        )
        self.assertEqual(entry["pages"][1]["suggestionCount"], 1)


if __name__ == "__main__":
    unittest.main()
