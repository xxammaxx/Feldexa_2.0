#!/usr/bin/env python3
"""Tests for the FEX-DE corpus selection/verification helper.

Run:
  python3 -m unittest tools/corpus/fex-de/test_select_corpus.py
"""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import shutil
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

SCRIPT_DIR = Path(__file__).resolve().parent
MODULE_PATH = SCRIPT_DIR / "select_corpus.py"
SPEC = importlib.util.spec_from_file_location("select_corpus", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
select = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(select)

SYNTHETIC = SCRIPT_DIR.parent / "synthetic" / "sf-001.pdf"


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class _CorpusFixture:
    """A temporary corpus root plus a two-entry frozen manifest."""

    def __init__(self) -> None:
        self.cleanup = tempfile.TemporaryDirectory()
        self.root = Path(self.cleanup.name)
        (self.root / "dev").mkdir()
        (self.root / "val").mkdir()
        self.dev_pdf = self.root / "dev" / "form-a.pdf"
        self.val_pdf = self.root / "val" / "form-b.pdf"
        shutil.copyfile(SYNTHETIC, self.dev_pdf)
        shutil.copyfile(SYNTHETIC, self.val_pdf)
        self.page_count = select.pdf_page_count(self.dev_pdf)
        self.entries = [
            self._entry("form-a", "bafoeg", "development", "dev/form-a.pdf"),
            self._entry("form-b", "wohngeld", "validation", "val/form-b.pdf"),
        ]
        self.manifest = {
            "schemaVersion": "1.1.0",
            "corpusVersion": "test-corpus-1",
            "entries": self.entries,
        }
        self.manifest_path = self.root / "manifest.json"
        self.write_manifest()

    def _entry(
        self, entry_id: str, family: str, split: str, local_path: str
    ) -> dict[str, Any]:
        pdf = self.root / local_path
        return {
            "id": entry_id,
            "family": family,
            "split": split,
            "localPath": local_path,
            "sha256": _sha256(pdf),
            "sizeBytes": pdf.stat().st_size,
            "pageCount": self.page_count,
            "title": f"Test form {entry_id}",
        }

    def write_manifest(self) -> None:
        self.manifest_path.write_text(
            json.dumps(self.manifest, indent=1), encoding="utf-8"
        )

    def close(self) -> None:
        self.cleanup.cleanup()


class SelectionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.fixture = _CorpusFixture()

    def tearDown(self) -> None:
        self.fixture.close()

    def test_selects_by_split_family_and_id_in_manifest_order(self) -> None:
        manifest = self.fixture.manifest
        self.assertEqual(
            [entry["id"] for entry in select.select_entries(manifest)],
            ["form-a", "form-b"],
        )
        self.assertEqual(
            [
                entry["id"]
                for entry in select.select_entries(manifest, splits=["validation"])
            ],
            ["form-b"],
        )
        self.assertEqual(
            [
                entry["id"]
                for entry in select.select_entries(manifest, families=["bafoeg"])
            ],
            ["form-a"],
        )
        self.assertEqual(
            [
                entry["id"]
                for entry in select.select_entries(manifest, ids=["form-b"])
            ],
            ["form-b"],
        )
        self.assertEqual(
            [
                entry["id"]
                for entry in select.select_entries(
                    manifest, splits=["development"], ids=["form-a"]
                )
            ],
            ["form-a"],
        )

    def test_unknown_filters_fail_closed(self) -> None:
        manifest = self.fixture.manifest
        for kwargs in (
            {"splits": ["holdout"]},
            {"families": ["unknown-family"]},
            {"ids": ["missing-form"]},
        ):
            with self.subTest(kwargs=kwargs):
                with self.assertRaises(select.SelectionError):
                    select.select_entries(manifest, **kwargs)

    def test_filter_combination_with_no_match_fails(self) -> None:
        with self.assertRaises(select.SelectionError):
            select.select_entries(
                self.fixture.manifest, splits=["validation"], ids=["form-a"]
            )

    def test_prepare_emits_staged_manifest(self) -> None:
        staged = select.prepare(
            self.fixture.manifest_path,
            self.fixture.root,
            splits=["validation"],
            device_dir="/data/local/tmp/stage/",
        )
        self.assertEqual(staged["schemaVersion"], 1)
        self.assertEqual(staged["corpusVersion"], "test-corpus-1")
        self.assertEqual(staged["deviceDirectory"], "/data/local/tmp/stage")
        self.assertEqual(len(staged["forms"]), 1)
        form = staged["forms"][0]
        self.assertEqual(form["id"], "form-b")
        self.assertEqual(form["family"], "wohngeld")
        self.assertEqual(form["split"], "validation")
        self.assertEqual(form["displayName"], "form-b.pdf")
        self.assertEqual(form["localPath"], "val/form-b.pdf")
        self.assertEqual(
            form["sourcePath"], "/data/local/tmp/stage/form-b.pdf"
        )
        self.assertEqual(form["pageCount"], self.fixture.page_count)
        self.assertEqual(form["sizeBytes"], self.fixture.val_pdf.stat().st_size)

    def test_missing_file_fails(self) -> None:
        self.fixture.val_pdf.unlink()
        with self.assertRaises(select.SelectionError) as caught:
            select.verify_entries(self.fixture.root, self.fixture.entries)
        self.assertIn("missing host file", str(caught.exception))
        self.assertIn("form-b", str(caught.exception))

    def test_hash_mismatch_fails(self) -> None:
        entry = copy.deepcopy(self.fixture.entries[1])
        entry["sha256"] = "0" * 64
        with self.assertRaises(select.SelectionError) as caught:
            select.verify_entries(self.fixture.root, [entry])
        self.assertIn("sha256", str(caught.exception))
        self.assertIn("form-b", str(caught.exception))

    def test_size_mismatch_fails(self) -> None:
        entry = copy.deepcopy(self.fixture.entries[1])
        entry["sizeBytes"] = entry["sizeBytes"] + 1
        with self.assertRaises(select.SelectionError) as caught:
            select.verify_entries(self.fixture.root, [entry])
        self.assertIn("size", str(caught.exception))

    def test_page_count_mismatch_fails(self) -> None:
        entry = copy.deepcopy(self.fixture.entries[1])
        entry["pageCount"] = entry["pageCount"] + 1
        with self.assertRaises(select.SelectionError) as caught:
            select.verify_entries(self.fixture.root, [entry])
        self.assertIn("pageCount", str(caught.exception))

    def test_unsafe_local_paths_fail_closed(self) -> None:
        for local_path in ("/etc/passwd", "../outside.pdf", "val/../../x.pdf"):
            with self.subTest(local_path=local_path):
                entry = copy.deepcopy(self.fixture.entries[1])
                entry["localPath"] = local_path
                with self.assertRaises(select.SelectionError):
                    select.resolve_local_path(self.fixture.root, entry)

    def test_symlink_escape_fails(self) -> None:
        outside = tempfile.TemporaryDirectory()
        self.addCleanup(outside.cleanup)
        target = Path(outside.name) / "outside.pdf"
        shutil.copyfile(SYNTHETIC, target)
        link = self.fixture.root / "val" / "escape.pdf"
        link.symlink_to(target)
        entry = copy.deepcopy(self.fixture.entries[1])
        entry["localPath"] = "val/escape.pdf"
        entry["sha256"] = _sha256(target)
        entry["sizeBytes"] = target.stat().st_size
        with self.assertRaises(select.SelectionError) as caught:
            select.verify_entries(self.fixture.root, [entry])
        self.assertIn("resolves outside the corpus root", str(caught.exception))

    def test_duplicate_manifest_id_fails(self) -> None:
        self.fixture.manifest["entries"][1]["id"] = "form-a"
        self.fixture.write_manifest()
        with self.assertRaises(select.SelectionError) as caught:
            select.load_manifest(self.fixture.manifest_path)
        self.assertIn("duplicate entry id", str(caught.exception))

    def test_duplicate_local_path_in_selection_fails(self) -> None:
        entries = copy.deepcopy(self.fixture.entries)
        entries[1]["localPath"] = entries[0]["localPath"]
        entries[1]["sha256"] = entries[0]["sha256"]
        entries[1]["sizeBytes"] = entries[0]["sizeBytes"]
        with self.assertRaises(select.SelectionError) as caught:
            select.verify_entries(self.fixture.root, entries)
        self.assertIn("localPath is used twice", str(caught.exception))

    def test_unsafe_device_dir_is_rejected(self) -> None:
        for device_dir in (
            "data/local/tmp/stage",
            "/data/local/tmp/../sdcard/stage",
            "/data/local/tmp/./stage",
            "/data//local/tmp/stage",
            "/",
            "",
        ):
            with self.subTest(device_dir=device_dir):
                with self.assertRaises(select.SelectionError):
                    select.normalize_device_dir(device_dir)
        self.assertEqual(
            select.normalize_device_dir("/data/local/tmp/stage///"),
            "/data/local/tmp/stage",
        )
        with self.assertRaises(select.SelectionError):
            select.prepare(
                self.fixture.manifest_path,
                self.fixture.root,
                device_dir="/data/local/tmp/../sdcard/stage",
            )

    def test_empty_selection_fails(self) -> None:
        self.fixture.manifest["entries"] = []
        self.fixture.write_manifest()
        with self.assertRaises(select.SelectionError):
            select.load_manifest(self.fixture.manifest_path)

    def test_cli_writes_staged_manifest(self) -> None:
        output = self.fixture.root / "staged.json"
        exit_code = select.main(
            [
                "--manifest",
                str(self.fixture.manifest_path),
                "--corpus-root",
                str(self.fixture.root),
                "--split",
                "development",
                "--output",
                str(output),
            ]
        )
        self.assertEqual(exit_code, 0)
        staged = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual([form["id"] for form in staged["forms"]], ["form-a"])

    def test_cli_verification_failure_returns_one(self) -> None:
        self.fixture.val_pdf.unlink()
        exit_code = select.main(
            [
                "--manifest",
                str(self.fixture.manifest_path),
                "--corpus-root",
                str(self.fixture.root),
                "--form",
                "form-b",
            ]
        )
        self.assertEqual(exit_code, 1)

    def test_cli_missing_root_returns_two(self) -> None:
        with mock.patch.dict("os.environ", {}, clear=True):
            exit_code = select.main(
                ["--manifest", str(self.fixture.manifest_path)]
            )
        self.assertEqual(exit_code, 2)


if __name__ == "__main__":
    unittest.main()
