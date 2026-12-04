import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from recognition_optimizer.benchmark.registry import (  # noqa: E402
    RegistryError, build_registry, load_run_index,
)
from _fixtures import (  # noqa: E402
    SHA_DEV, SHA_DEV_B, SHA_HOLD, SHA_VAL, field, rect, suggestion,
    write_field_gt, write_manifest, write_run, write_run_index,
)


class RegistryTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.gt_root = self.root / "gt"
        self._write_case()

    def _write_case(self):
        dev_fields = [field("d1", 0, rect(10, 10, 100, 12), label="Miete")]
        write_field_gt(self.gt_root / "development/a.json", suite_id="a",
                       family="devfam", split="development", source_sha=SHA_DEV,
                       fields=dev_fields)
        write_field_gt(self.gt_root / "development/b.json", suite_id="b",
                       family="devfam2", split="development", source_sha=SHA_DEV_B,
                       fields=[field("d2", 0, rect(10, 40, 100, 12), label="Betrag")])
        write_field_gt(self.gt_root / "validation/v.json", suite_id="v",
                       family="valfam", split="validation", source_sha=SHA_VAL,
                       fields=[field("v1", 0, rect(10, 10, 100, 12), label="Datum")])
        write_field_gt(self.gt_root / "holdout/h.json", suite_id="h",
                       family="holdfam", split="holdout", source_sha=SHA_HOLD,
                       fields=[field("h1", 0, rect(10, 10, 100, 12), label="Ort")])
        write_manifest(self.root / "manifest.json", [
            {"id": "a", "family": "devfam", "split": "development",
             "path": "development/a.json", "sha256": SHA_DEV},
            {"id": "b", "family": "devfam2", "split": "development",
             "path": "development/b.json", "sha256": SHA_DEV_B},
            {"id": "v", "family": "valfam", "split": "validation",
             "path": "validation/v.json", "sha256": SHA_VAL},
            {"id": "h", "family": "holdfam", "split": "holdout",
             "path": "holdout/h.json", "sha256": SHA_HOLD},
        ])

    def registry(self):
        return build_registry(self.root / "manifest.json", self.gt_root)

    def test_entries_are_ordered_and_carry_explicit_identity(self):
        registry = self.registry()
        self.assertEqual([entry.form_id for entry in registry.entries],
                         ["a", "b", "v", "h"])
        entry = registry.get("a")
        self.assertEqual(entry.split, "development")
        self.assertEqual(entry.family, "devfam")
        self.assertEqual(entry.source_sha256, SHA_DEV)
        self.assertEqual(len(entry.gt_sha256), 64)
        self.assertEqual(entry.field_count, 1)
        self.assertEqual(registry.summary()["bySplit"],
                         {"development": 2, "validation": 1, "holdout": 1})

    def test_family_cannot_cross_splits(self):
        write_field_gt(self.gt_root / "validation/v2.json", suite_id="v2",
                       family="devfam", split="validation", source_sha=SHA_VAL,
                       fields=[field("v2", 0, rect(1, 1, 10, 10))])
        write_manifest(self.root / "manifest.json", [
            {"id": "a", "family": "devfam", "split": "development",
             "path": "development/a.json", "sha256": SHA_DEV},
            {"id": "v2", "family": "devfam", "split": "validation",
             "path": "validation/v2.json", "sha256": SHA_VAL},
        ])
        with self.assertRaises(RegistryError):
            self.registry()

    def test_gt_must_live_under_its_split_directory(self):
        write_manifest(self.root / "manifest.json", [
            {"id": "v", "family": "valfam", "split": "validation",
             "path": "development/v.json", "sha256": SHA_VAL},
        ])
        with self.assertRaises(RegistryError):
            self.registry()

    def test_source_sha_mismatch_between_gt_and_manifest(self):
        write_manifest(self.root / "manifest.json", [
            {"id": "a", "family": "devfam", "split": "development",
             "path": "development/a.json", "sha256": SHA_VAL},
        ])
        with self.assertRaises(RegistryError):
            self.registry()

    def test_split_policy_by_purpose(self):
        registry = self.registry()
        self.assertEqual(registry.assert_split_allowed("a", "development-tuning").form_id, "a")
        with self.assertRaises(RegistryError):
            registry.assert_split_allowed("v", "development-tuning")
        self.assertEqual(registry.assert_split_allowed("v", "validation-check").form_id, "v")
        with self.assertRaises(RegistryError):
            registry.assert_split_allowed("h", "validation-check")
        self.assertEqual(registry.assert_split_allowed("h", "holdout-report").form_id, "h")
        with self.assertRaises(RegistryError):
            registry.assert_split_allowed("a", "unknown-purpose")
        self.assertEqual([entry.form_id for entry in registry.selectable_entries()],
                         ["a", "b"])

    def test_run_index_matches_and_excludes_by_source_sha(self):
        registry = self.registry()
        good = write_run(self.root / "runs/a.json", form_id="a", family="devfam",
                         split="development", source_sha=SHA_DEV,
                         suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12), label="Miete")])
        bad = write_run(self.root / "runs/v.json", form_id="v", family="valfam",
                        split="validation", source_sha=SHA_DEV,
                        suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12))])
        index_path = write_run_index(self.root / "runs/index.json", {
            "a": {"A": {"path": "a.json", "sourceSha256": SHA_DEV,
                        "evidenceClass": "EMULATOR"}},
            "v": {"A": {"path": "v.json", "sourceSha256": SHA_DEV}},
        })
        index = load_run_index(index_path, registry)
        self.assertIsNotNone(index.get("a", "A"))
        self.assertIsNone(index.get("v", "A"))
        self.assertEqual(len(index.mismatches), 1)
        self.assertEqual(index.mismatches[0].reason, "source-sha-mismatch")
        self.assertTrue(good.exists() and bad.exists())

    def test_run_index_rejects_unknown_form_and_variant(self):
        registry = self.registry()
        unknown = write_run_index(self.root / "runs/unknown.json", {
            "nope": {"A": {"path": "a.json", "sourceSha256": SHA_DEV}}})
        with self.assertRaises(RegistryError):
            load_run_index(unknown, registry)
        bad_variant = write_run_index(self.root / "runs/bad.json", {
            "a": {"Z": {"path": "a.json", "sourceSha256": SHA_DEV}}})
        with self.assertRaises(RegistryError):
            load_run_index(bad_variant, registry)

    def test_missing_run_file_is_excluded_when_allowed(self):
        registry = self.registry()
        index_path = write_run_index(self.root / "runs/missing.json", {
            "a": {"A": {"path": "absent.json", "sourceSha256": SHA_DEV}}})
        with self.assertRaises(RegistryError):
            load_run_index(index_path, registry)
        index = load_run_index(index_path, registry, allow_missing=True)
        self.assertEqual(index.mismatches[0].reason, "missing-run")

    def test_excluded_entries_are_recorded_without_loading(self):
        registry = self.registry()
        write_run(self.root / "runs/a.json", form_id="a", family="devfam",
                  split="development", source_sha=SHA_DEV,
                  suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12))])
        path = write_run_index(self.root / "runs/excluded.json", {
            "a": {"A": {"path": "a.json", "sourceSha256": SHA_DEV}},
        })
        payload = __import__("json").loads(path.read_text())
        payload["excluded"] = [{
            "formId": "a", "variant": "A", "pathLabel": "other-edition.json",
            "sourceSha256": SHA_VAL, "reason": "edition-mismatch",
            "note": "other print edition"}]
        path.write_text(__import__("json").dumps(payload), encoding="utf-8")
        index = load_run_index(path, registry)
        self.assertEqual(len(index.mismatches), 1)
        self.assertEqual(index.mismatches[0].reason, "edition-mismatch")
        self.assertEqual(index.mismatches[0].path_label, "other-edition.json")

    def test_manifest_kind_and_shape_are_checked(self):
        bad = self.root / "bad.json"
        bad.write_text('{"kind": "something-else", "forms": []}', encoding="utf-8")
        with self.assertRaises(RegistryError):
            build_registry(bad, self.gt_root)


if __name__ == "__main__":
    unittest.main()
