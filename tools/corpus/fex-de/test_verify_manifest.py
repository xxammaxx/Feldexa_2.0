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
import subprocess
import sys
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
common = importlib.import_module("fex_de_common")

BUILDER_PATH = SCRIPT_DIR / "build_manifest.py"
BSPEC = importlib.util.spec_from_file_location("build_manifest", BUILDER_PATH)
assert BSPEC is not None and BSPEC.loader is not None
builder = importlib.util.module_from_spec(BSPEC)
BSPEC.loader.exec_module(builder)

FIXTURE = SCRIPT_DIR.parent / "synthetic" / "sf-001.pdf"
COMMITTED_MANIFEST = SCRIPT_DIR / "manifest.json"
SCHEMA = SCRIPT_DIR / "manifest.schema.json"


def _scan_evidence(path: Path) -> dict[str, Any]:
    return verifier.text_layer_evidence(
        verifier.scan_text_personal_data(verifier._pdf_text(path))
    )


FIXTURE_SCAN = _scan_evidence(FIXTURE)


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
    download_url: str = "https://example.org/form.pdf",
    page_size: dict[str, float] | None = None,
    pdf_version: str = "1.7",
    rotation: int = 0,
    acro_form: dict[str, Any] | None = None,
    blank_evidence: dict[str, Any] | None = None,
    text_layer_scan: dict[str, Any] | None = None,
) -> dict[str, Any]:
    return {
        "id": entry_id,
        "family": family,
        "title": title,
        "publisher": "Test authority",
        "sourcePage": "https://example.org/form",
        "downloadUrl": download_url,
        "retrievedAt": "2026-12-03",
        "httpStatus": 200,
        "version": "1",
        "templateLineage": lineage,
        "split": split,
        "localPath": local_path,
        "sha256": sha256,
        "sizeBytes": size_bytes,
        "pageCount": page_count,
        "pageSize": page_size or {"widthPt": 595.28, "heightPt": 841.89},
        "rotation": rotation,
        "pdfVersion": pdf_version,
        "acroForm": acro_form
        or {
            "present": False,
            "fieldCount": 0,
            "filledWidgetValues": 0,
            "fieldTypes": {},
        },
        "blankEvidence": blank_evidence
        or {
            "filledWidgetValues": 0,
            "filledValueKinds": [],
            "textLayerPersonalData": False,
            "textLayerScan": text_layer_scan or FIXTURE_SCAN,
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
        "schemaVersion": "1.1.0",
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


def _escape_pdf(text: str) -> str:
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def _simple_pdf(
    text: str, *, calculation: bool = False, field: bool = False
) -> bytes:
    """Build a one-page PDF with an optional ``/V (0)`` field.

    ``calculation=True`` adds ``/AA /C`` with ``AFSimple_Calculate``;
    ``field=True`` adds the same numeric-zero field without the action.
    """
    has_field = calculation or field
    content = (
        f"BT /F1 10 Tf 56 780 Td ({_escape_pdf(text)}) Tj ET\n"
    ).encode("latin-1")
    page_extra = b" /Annots [6 0 R]" if has_field else b""
    catalog_extra = (
        b" /AcroForm << /Fields [6 0 R] /DA (/Helv 0 Tf 0 g) "
        b"/DR << /Font << /Helv 5 0 R >> >> >>"
        if has_field
        else b""
    )
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R" + catalog_extra + b" >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        (
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
            b"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R"
            + page_extra
            + b" >>"
        ),
        b"<< /Length %d >>\nstream\n" % len(content) + content + b"endstream",
        (
            b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica "
            b"/Encoding /WinAnsiEncoding >>"
        ),
    ]
    if has_field:
        widget = (
            b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (sum) /V (0) "
            b"/Rect [56 690 356 708] /F 4 /P 3 0 R /DA (/Helv 10 Tf 0 g)"
        )
        if calculation:
            widget += b" /AA << /C 7 0 R >>"
        objects.append(widget + b" >>")
        if calculation:
            objects.append(
                b"<< /S /JavaScript "
                b'/JS (AFSimple_Calculate\\("SUM", new Array \\("a"\\)\\);) >>'
            )
    output = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(output))
        output += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    xref = len(output)
    output += b"xref\n0 %d\n" % (len(objects) + 1)
    output += b"0000000000 65535 f \n"
    for offset in offsets:
        output += b"%010d 00000 n \n" % offset
    output += (
        b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n"
        % (len(objects) + 1, xref)
    )
    return bytes(output)


def _split_parent_pdf() -> bytes:
    """One field split into a parent field and a widget holding ``/AA /C``."""
    content = (
        b"BT /F1 10 Tf 56 780 Td (Synthetic split field) Tj ET\n"
    )
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [6 0 R] "
        b"/DA (/Helv 0 Tf 0 g) /DR << /Font << /Helv 5 0 R >> >> >> >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
        b"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R "
        b"/Annots [7 0 R] >>",
        b"<< /Length %d >>\nstream\n" % len(content) + content + b"endstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica "
        b"/Encoding /WinAnsiEncoding >>",
        b"<< /FT /Tx /T (sum) /V (0) /Kids [7 0 R] >>",
        b"<< /Type /Annot /Subtype /Widget /Parent 6 0 R "
        b"/Rect [56 690 356 708] /F 4 /P 3 0 R /DA (/Helv 10 Tf 0 g) "
        b"/AA << /C 8 0 R >> >>",
        b"<< /S /JavaScript "
        b'/JS (AFSimple_Calculate\\("SUM", new Array \\("a"\\)\\);) >>',
    ]
    output = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(output))
        output += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    xref = len(output)
    output += b"xref\n0 %d\n" % (len(objects) + 1)
    output += b"0000000000 65535 f \n"
    for offset in offsets:
        output += b"%010d 00000 n \n" % offset
    output += (
        b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n"
        % (len(objects) + 1, xref)
    )
    return bytes(output)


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

    def assert_fails_with(
        self, fragment: str, manifest: dict[str, Any] | None = None
    ) -> None:
        with self.assertRaises(verifier.VerificationError) as context:
            self.verify(manifest)
        self.assertIn(fragment, str(context.exception))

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

    def test_page_size_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["pageSize"]["widthPt"] += 1
        self.assert_fails(manifest)

    def test_rotation_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["rotation"] = 90
        self.assert_fails(manifest)

    def test_pdf_version_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["pdfVersion"] = "1.6"
        self.assert_fails(manifest)

    def test_blank_publisher_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["publisher"] = "   "
        self.assert_fails(manifest)

    def test_duplicate_download_url_fails(self) -> None:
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
            )
        )
        self.assert_fails(manifest)

    def test_text_scan_count_mismatch_fails(self) -> None:
        manifest = copy.deepcopy(self.valid_manifest)
        manifest["entries"][0]["blankEvidence"]["textLayerScan"][
            "personalDataMatches"
        ] = 1
        self.assert_fails(manifest)

    def test_personal_text_layer_fails(self) -> None:
        data = _simple_pdf(
            "Name: Max Beispiel, Hauptstraße 12, max.beispiel@example.org",
            calculation=False,
        )
        self.pdf.write_bytes(data)
        actual = _scan_evidence(self.pdf)
        self.assertGreater(actual["personalDataMatches"], 0)
        manifest = copy.deepcopy(self.valid_manifest)
        entry = manifest["entries"][0]
        entry["sha256"] = hashlib.sha256(data).hexdigest()
        entry["sizeBytes"] = len(data)
        entry["pageCount"] = 1
        entry["pageSize"] = {"widthPt": 595.0, "heightPt": 842.0}
        entry["blankEvidence"]["textLayerScan"] = actual
        self.assert_fails(manifest)

    def test_calculation_action_falls_back_to_widget_object(self) -> None:
        data = _split_parent_pdf()
        self.pdf.write_bytes(data)
        fields = verifier._acroform_fields(self.pdf)
        action = verifier.field_calculation_action(self.pdf, fields[0])
        self.assertIsNotNone(action)
        self.assertTrue(verifier.is_calculate_action(action))

    def test_calculated_zero_requires_calculate_action(self) -> None:
        action_data = _simple_pdf("Synthetic calculation fixture", calculation=True)
        self.pdf.write_bytes(action_data)
        scan = _scan_evidence(self.pdf)
        acro_form = {
            "present": True,
            "fieldCount": 1,
            "filledWidgetValues": 1,
            "fieldTypes": {"/Tx": 1},
        }
        blank_evidence = {
            "filledWidgetValues": 1,
            "filledValueKinds": ["calculated-zero"],
            "textLayerPersonalData": False,
            "textLayerScan": scan,
        }
        entry = _entry(
            sha256=hashlib.sha256(action_data).hexdigest(),
            size_bytes=len(action_data),
            page_count=1,
            page_size={"widthPt": 595.0, "heightPt": 842.0},
            acro_form=acro_form,
            blank_evidence=blank_evidence,
        )
        manifest = _manifest([entry])
        self.assertEqual(self.verify(manifest)["status"], "PASS")

        plain_data = _simple_pdf(
            "Synthetic calculation fixture", field=True
        )
        self.pdf.write_bytes(plain_data)
        entry["sha256"] = hashlib.sha256(plain_data).hexdigest()
        entry["sizeBytes"] = len(plain_data)
        entry["blankEvidence"]["textLayerScan"] = _scan_evidence(self.pdf)
        self.assert_fails_with("unconfirmed-zero", manifest)


class BuildRunPolicyTest(unittest.TestCase):
    def test_exit_3_is_fatal_by_default(self) -> None:
        command = [sys.executable, "-c", "import sys; sys.exit(3)"]
        with self.assertRaises(builder.BuildError):
            builder._run(command)

    def test_exit_3_is_accepted_only_with_warning_opt_in(self) -> None:
        command = [sys.executable, "-c", "import sys; sys.exit(3)"]
        completed = builder._run(command, accept_warning=True)
        self.assertEqual(completed.returncode, 3)


class TextScanTest(unittest.TestCase):
    def test_personal_patterns_are_flagged(self) -> None:
        text = (
            "Name: Max Beispiel, Hauptstraße 12, max.beispiel@example.org, "
            "Tel. 030 1234567, IBAN DE89 3704 0044 0532 0130 00"
        )
        findings = verifier.scan_text_personal_data(text)
        categories = {item.category for item in findings}
        self.assertTrue(
            {"email", "iban", "phone", "address", "person-name"} <= categories
        )
        self.assertTrue(
            all(item.classification == "personal-data" for item in findings)
        )

    def test_official_contact_context_is_not_personal(self) -> None:
        text = (
            "Landeshauptstadt München\n"
            "Amt für Soziale Sicherung\n"
            "E-Mail: datenschutz@muenchen.de\n"
            "Örleansplatz 11, 81667 München"
        )
        evidence = verifier.text_layer_evidence(
            verifier.scan_text_personal_data(text)
        )
        self.assertEqual(evidence["personalDataMatches"], 0)
        self.assertGreater(
            evidence["contextualMatches"].get("official-contact", 0), 0
        )

    def test_fictional_muster_context_is_not_personal(self) -> None:
        text = "Musterstadt\nMusterstraße 1\nHerr Max Mustermann"
        evidence = verifier.text_layer_evidence(
            verifier.scan_text_personal_data(text)
        )
        self.assertEqual(evidence["personalDataMatches"], 0)
        self.assertGreater(
            evidence["contextualMatches"].get("fictional-example", 0), 0
        )


class CalculationClassifierTest(unittest.TestCase):
    def test_zero_without_action_is_unconfirmed(self) -> None:
        self.assertEqual(
            verifier.classify_field_value({"value": "u:0"}),
            "unconfirmed-zero",
        )
        self.assertNotIn("unconfirmed-zero", verifier.ALLOWED_VALUE_KINDS)
        self.assertEqual(
            verifier.classify_field_value(
                {"value": "u:0"}, calculated_zero_verified=True
            ),
            "calculated-zero",
        )

    def test_qpdf_exit_3_accepts_only_nonempty_output(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            qpdf = Path(directory) / "qpdf"
            qpdf.write_text(
                "#!/bin/sh\n"
                'printf "<< /S /JavaScript /JS (AFSimple_Calculate) >>"\n'
                "exit 3\n",
                encoding="utf-8",
            )
            qpdf.chmod(0o755)
            text = common._qpdf_show_object(
                Path("ignored.pdf"), "1 0 R", qpdf=str(qpdf)
            )
            self.assertIn("AFSimple_Calculate", text)

            qpdf.write_text("#!/bin/sh\nexit 3\n", encoding="utf-8")
            qpdf.chmod(0o755)
            with self.assertRaises(common.CalculationProbeError):
                common._qpdf_show_object(
                    Path("ignored.pdf"), "1 0 R", qpdf=str(qpdf)
                )

    def test_parent_reference_is_bare(self) -> None:
        self.assertEqual(
            common._parent_reference("<< /Parent 9 0 R /V (0) >>"),
            "9 0 R",
        )

    def test_field_object_roots_prefer_parent_then_widget(self) -> None:
        self.assertEqual(
            common._field_object_roots(
                {
                    "parent": "6 0 R",
                    "object": "7 0 R",
                    "annotation": {"object": "7 0 R"},
                }
            ),
            ["6 0 R", "7 0 R"],
        )

    def test_calculate_action_detection(self) -> None:
        self.assertFalse(
            verifier.is_calculate_action(
                '<< /S /JavaScript /JS (AFNumber_Format(2, 2, 0, 0, "", true);) >>'
            )
        )
        self.assertTrue(
            verifier.is_calculate_action(
                '<< /S /JavaScript /JS (AFSimple_Calculate("SUM", '
                'new Array ("a", "b"));) >>'
            )
        )


class CommittedManifestTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.manifest = json.loads(COMMITTED_MANIFEST.read_text(encoding="utf-8"))
        cls.schema = json.loads(SCHEMA.read_text(encoding="utf-8"))

    def test_schema_is_valid(self) -> None:
        verifier.validate_schema(self.manifest, self.schema, self.schema)
        self.assertEqual(self.manifest["schemaVersion"], "1.1.0")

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
            scan = entry["blankEvidence"]["textLayerScan"]
            self.assertEqual(scan["method"], verifier.TEXT_SCAN_METHOD)
            self.assertEqual(scan["personalDataMatches"], 0)
            self.assertEqual(scan["personalDataCategories"], [])
            self.assertTrue(
                set(entry["blankEvidence"]["filledValueKinds"])
                <= verifier.ALLOWED_VALUE_KINDS
            )


if __name__ == "__main__":
    unittest.main(verbosity=2)
