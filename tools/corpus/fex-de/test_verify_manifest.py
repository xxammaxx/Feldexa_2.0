#!/usr/bin/env python3
"""Tests for the FEX-DE corpus manifest verifier and the frozen manifest.

Run:
  python3 -m unittest tools/corpus/fex-de/test_verify_manifest.py
"""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
VERIFIER_PATH = SCRIPT_DIR / "verify_manifest.py"
SPEC = importlib.util.spec_from_file_location("verify_manifest", VERIFIER_PATH)
assert SPEC is not None and SPEC.loader is not None
verifier = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verifier)

FIXTURE = SCRIPT_DIR.parent / "synthetic" / "sf-001.pdf"
COMMITTED_MANIFEST = SCRIPT_DIR / "manifest.json"
SCHEMA = SCRIPT_DIR / "manifest.schema.json"


def _entry(
    *,
    sha256: str,
    size_bytes: int,
    page_count: int,
    entry_id: str = "test-wohngeld",
    local_path: str = "wohngeld/test.pdf",
    title: str = "Test form",
    family: str = "wohngeld",
    split: str = "validation",
    lineage: str = "test-lineage",
) -> dict[str, Any]:
    return {
        "id": entry_id,
        "family": family,
        "title": title,
        "publisher": "Test authority",
        "sourcePage": "https://example.org/form",
        "downloadUrl": "https://example.org/form.pdf",
        "retrievedAt": "2026-12-03",
        "httpStatus": 200,
        "version": "1",
        "templateLineage": lineage,
        "split": split,
        "localPath": local_path,
        "sha256": sha256,
        "sizeBytes": size_bytes,
        "pageCount": page_count,
        "pageSize": {"widthPt": 595.28, "heightPt": 841.89},
        "rotation": 0,
        "pdfVersion": "1.7",
        "acroForm": {
            "present": False,
            "fieldCount": 0,
            "filledWidgetValues": 0,
            "fieldTypes": {},
        },
        "blankEvidence": {
            "filledWidgetValues": 0,
            "filledValueKinds": [],
            "textLayerPersonalData": False,
        },
        "terms": {
            "download": "official public blank form, free of charge",
            "license": "not-stated",
            "legalBasis": "amtliches Werk, § 5 UrhG (assessment only)",
            "clearance": "pending-owner-confirmation",
        },
        "verification": {
            "sha256": True,
            "sizeBytes": True,
            "pageCount": True,
            "blankValues": True,
        },
    }


def _manifest(entries: list[dict[str, Any]]) -> dict[str, Any]:
    family_counts: dict[str, int] = {}
    split_counts = {"development": 0, "validation": 0, "holdout": 0}
    for entry in entries:
        family_counts[entry["family"]] = family_counts.get(entry["family"], 0) + 1
        split_counts[entry["split"]] += 1
    splits = {}
    for split in verifier.SPLITS:
        selected = [entry for entry in entries if entry["split"] == split]
        splits[split] = {
            "purpose": f"{split} test split",
            "families": sorted({entry["family"] for entry in selected}),
            "count": len(selected),
            "ids": sorted(entry["id"] for entry in selected),
        }
    return {
        "schemaVersion": "1.0.0",
        "corpusVersion": "test-0.0.1",
        "kind": "fex-de-reference-corpus-manifest",
        "freeze": {
            "frozenAt": "2026-12-03",
            "verifiedAt": "2026-12-03",
            "baseCommit": "a" * 40,
            "status": "frozen-pending-rights-clearance",
            "verification": "test",
        },
        "storage": {
            "kind": "host-local",
            "rootEnv": "FEX_DE_CORPUS_DIR",
            "pdfsInRepository": False,
        },
        "summary": {
            "formCount": len(entries),
            "familyCount": len(family_counts),
            "pageCount": sum(entry["pageCount"] for entry in entries),
            "splitCounts": split_counts,
            "familyCounts": family_counts,
            "verifiedSha256": len(entries),
            "verifiedPageCounts": len(entries),
            "blankFormCount": len(entries),
            "minimumsMet": True,
        },
        "splits": splits,
        "entries": entries,
        "rightsNotice": "Test rights notice.",
        "limitations": ["Test limitation."],
        "noGroundTruth": True,
        "noPersonalData": True,
    }


class VerifyManifestTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.corpus = self.root / "corpus"
        self.manifest_dir = self.root / "manifest"
        (self.corpus / "wohngeld").mkdir(parents=True)
        self.manifest_dir.mkdir()
        self.pdf = self.corpus / "wohngeld" / "test.pdf"
        self.data = FIXTURE.read_bytes()
        self.pdf.write_bytes(self.data)
        self.sha256 = hashlib.sha256(self.data).hexdigest()
        self.manifest_path = self.manifest_dir / "manifest.json"
        self.valid_manifest = _manifest(
            [
                _entry(
                    sha256=self.sha256,
                    size_bytes=len(self.data),
                    page_count=2,
                )
            ]
        )
        self.write(self.valid_manifest)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write(self, manifest: dict[str, Any]) -> None:
        self.manifest_path.write_text(
            json.dumps(manifest, indent=1), encoding="utf-8"
        )

    def verify(self, manifest: dict[str, Any] | None = None) -> dict[str, Any]:
        if manifest is not None:
            self.write(manifest)
        return verifier.verify_manifest(
            self.manifest_path,
            self.corpus,
            schema_path=SCHEMA,
            minimum_forms=1,
            minimum_families=1,
        )

    def assert_fails(self, manifest: dict[str, Any] | None = None) -> None:
        with self.assertRaises(verifier.VerificationError):
            self.verify(manifest)

    def test_valid_manifest_passes(self) -> None:
        report = self.verify()
        self.assertEqual(report["status"], "PASS")
        self.assertEqual(report["forms"], 1)
        self.assertEqual(report["pages"], 2)

    def test_schema_version_is_enforced(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["schemaVersion"] = "0.9.0"
        self.assert_fails(manifest)

    def test_sha256_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["sha256"] = "0" * 64
        self.assert_fails(manifest)

    def test_missing_pdf_fails(self) -> None:
        self.pdf.unlink()
        self.assert_fails()

    def test_page_count_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["pageCount"] = 3
        manifest["summary"]["pageCount"] = 3
        self.assert_fails(manifest)

    def test_size_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["sizeBytes"] += 1
        self.assert_fails(manifest)

    def test_duplicate_sha256_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        second_pdf = self.corpus / "wohngeld" / "second.pdf"
        second_pdf.write_bytes(self.data)
        manifest["entries"].append(
            _entry(
                sha256=self.sha256,
                size_bytes=len(self.data),
                page_count=2,
                entry_id="test-second",
                local_path="wohngeld/second.pdf",
                title="Second test form",
            )
        )
        self.assert_fails(manifest)

    def test_family_crossing_split_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        second_data = self.data + b"\n% second fixture\n"
        second_pdf = self.corpus / "wohngeld" / "second.pdf"
        second_pdf.write_bytes(second_data)
        manifest["entries"].append(
            _entry(
                sha256=hashlib.sha256(second_data).hexdigest(),
                size_bytes=len(second_data),
                page_count=2,
                entry_id="test-second",
                local_path="wohngeld/second.pdf",
                title="Second test form",
                split="development",
            )
        )
        self.assert_fails(manifest)

    def test_ground_truth_key_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["bbox"] = [1, 2, 3, 4]
        self.assert_fails(manifest)

    def test_coordinate_array_fails(self) -> None:
        with self.assertRaises(verifier.VerificationError):
            verifier._reject_geometry_and_personal(
                {"entry": {"shape": [0, 0, 10, 10]}}
            )

    def test_personal_string_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["title"] = "Kontakt a@b.de"
        self.assert_fails(manifest)

    def test_personal_key_fails(self) -> None:
        with self.assertRaises(verifier.VerificationError):
            verifier._reject_geometry_and_personal({"entry": {"iban": "x"}})

    def test_summary_count_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["summary"]["formCount"] = 2
        self.assert_fails(manifest)

    def test_split_ids_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["splits"]["validation"]["ids"] = ["other"]
        self.assert_fails(manifest)

    def test_frozen_with_pending_clearance_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["freeze"]["status"] = "frozen"
        self.assert_fails(manifest)

    def test_pdf_inside_manifest_directory_fails(self) -> None:
        (self.manifest_dir / "leak.pdf").write_bytes(self.data)
        self.assert_fails()

    def test_excluded_checksum_overlap_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["exclusions"] = {
            "count": 1,
            "items": [
                {
                    "title": "Excluded",
                    "reason": "Duplicate",
                    "sha256": self.sha256,
                    "pageCount": 2,
                }
            ],
        }
        self.assert_fails(manifest)


class CommittedManifestTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.manifest = json.loads(COMMITTED_MANIFEST.read_text(encoding="utf-8"))
        cls.schema = json.loads(SCHEMA.read_text(encoding="utf-8"))

    def test_schema_is_valid(self) -> None:
        verifier.validate_schema(self.manifest, self.schema, self.schema)
        self.assertEqual(self.manifest["schemaVersion"], "1.0.0")

    def test_frozen_counts(self) -> None:
        summary = self.manifest["summary"]
        self.assertEqual(summary["formCount"], 57)
        self.assertEqual(summary["familyCount"], 11)
        self.assertEqual(summary["pageCount"], 327)
        self.assertEqual(
            summary["splitCounts"],
            {"development": 26, "validation": 14, "holdout": 17},
        )
        self.assertTrue(summary["minimumsMet"])

    def test_no_ground_truth_or_personal_data(self) -> None:
        verifier._reject_geometry_and_personal(self.manifest)
        self.assertIs(self.manifest["noGroundTruth"], True)
        self.assertIs(self.manifest["noPersonalData"], True)

    def test_ids_hashes_and_paths_are_unique(self) -> None:
        entries = self.manifest["entries"]
        for field in ("id", "sha256", "localPath"):
            values = [entry[field] for entry in entries]
            self.assertEqual(len(values), len(set(values)), field)

    def test_splits_partition_by_family_and_lineage(self) -> None:
        entries = self.manifest["entries"]
        family_splits: dict[str, set[str]] = {}
        lineage_splits: dict[str, set[str]] = {}
        for entry in entries:
            family_splits.setdefault(entry["family"], set()).add(entry["split"])
            lineage_splits.setdefault(entry["templateLineage"], set()).add(
                entry["split"]
            )
        self.assertTrue(all(len(splits) == 1 for splits in family_splits.values()))
        self.assertTrue(all(len(splits) == 1 for splits in lineage_splits.values()))
        total = sum(
            node["count"] for node in self.manifest["splits"].values()
        )
        self.assertEqual(total, len(entries))

    def test_no_pdf_is_committed_with_the_manifest(self) -> None:
        self.assertFalse(list(SCRIPT_DIR.rglob("*.pdf")))

    def test_every_entry_has_provenance_terms_and_blank_evidence(self) -> None:
        for entry in self.manifest["entries"]:
            self.assertTrue(entry["sourcePage"].startswith("https://"))
            self.assertTrue(entry["downloadUrl"].startswith("https://"))
            self.assertEqual(entry["retrievedAt"], "2026-12-03")
            self.assertEqual(entry["terms"]["clearance"], "pending-owner-confirmation")
            self.assertIs(entry["blankEvidence"]["textLayerPersonalData"], False)
            self.assertTrue(
                set(entry["blankEvidence"]["filledValueKinds"])
                <= verifier.ALLOWED_VALUE_KINDS
            )


if __name__ == "__main__":
    unittest.main(verbosity=2)
