import json
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from recognition_optimizer.benchmark.registry import build_registry, load_run_index  # noqa: E402
from recognition_optimizer.benchmark.runs import InputError, load_prediction_run  # noqa: E402
from recognition_optimizer.benchmark.variants import (  # noqa: E402
    AssignmentEntry, AssignmentOutput, BenchmarkRunner, apply_assignments,
    parse_assignment_payload, parse_preprocess_payload,
)
from _fixtures import (  # noqa: E402
    SHA_DEV, SHA_HOLD, SHA_VAL, assignment, field, proxy_page, rect, suggestion,
    write_assignments, write_field_gt, write_manifest, write_preprocess, write_run,
    write_run_index,
)


class VariantTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.gt_root = self.root / "gt"
        self.development_fields = [
            field("f1", 0, rect(10, 10, 100, 12), label="Miete"),
            field("f2", 0, rect(10, 40, 100, 12), label="Betrag"),
        ]
        self.validation_fields = [
            field("g1", 0, rect(10, 10, 100, 12), label="Datum"),
            field("g2", 0, rect(10, 40, 100, 12), label="Ort"),
        ]
        write_field_gt(self.gt_root / "development/a.json", suite_id="a",
                       family="devfam", split="development", source_sha=SHA_DEV,
                       fields=self.development_fields)
        write_field_gt(self.gt_root / "validation/v.json", suite_id="v",
                       family="valfam", split="validation", source_sha=SHA_VAL,
                       fields=self.validation_fields)
        self.holdout_fields = [
            field("h1", 0, rect(10, 10, 100, 12), label="Kennzeichen"),
            field("h2", 0, rect(10, 40, 100, 12), label="Stelle"),
        ]
        write_field_gt(self.gt_root / "holdout/h.json", suite_id="h",
                       family="holdfam", split="holdout", source_sha=SHA_HOLD,
                       fields=self.holdout_fields)
        write_manifest(self.root / "manifest.json", [
            {"id": "a", "family": "devfam", "split": "development",
             "path": "development/a.json", "sha256": SHA_DEV},
            {"id": "v", "family": "valfam", "split": "validation",
             "path": "validation/v.json", "sha256": SHA_VAL},
            {"id": "h", "family": "holdfam", "split": "holdout",
             "path": "holdout/h.json", "sha256": SHA_HOLD},
        ])
        write_run(self.root / "runs/a.json", form_id="a", family="devfam",
                  split="development", source_sha=SHA_DEV,
                  suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12), label="Kaltmiete"),
                               suggestion("p2", 0, rect(10, 40, 100, 12), label="Betrag")])
        write_run(self.root / "runs/v.json", form_id="v", family="valfam",
                  split="validation", source_sha=SHA_VAL,
                  suggestions=[suggestion("q1", 0, rect(10, 10, 100, 12), label="falsch"),
                               suggestion("q2", 0, rect(10, 40, 100, 12), label="Ort")])
        write_run(self.root / "runs/h.json", form_id="h", family="holdfam",
                  split="holdout", source_sha=SHA_HOLD,
                  suggestions=[suggestion("r1", 0, rect(10, 10, 100, 12), label="falsch"),
                               suggestion("r2", 0, rect(10, 40, 100, 12), label="Stelle")])
        write_run_index(self.root / "runs/index.json", {
            "a": {"A": {"path": "a.json", "sourceSha256": SHA_DEV,
                        "evidenceClass": "EMULATOR"}},
            "v": {"A": {"path": "v.json", "sourceSha256": SHA_VAL,
                        "evidenceClass": "EMULATOR"}},
            "h": {"A": {"path": "h.json", "sourceSha256": SHA_HOLD,
                        "evidenceClass": "EMULATOR"}},
        })

    def runner(self, **kwargs):
        registry = build_registry(self.root / "manifest.json", self.gt_root)
        index = load_run_index(self.root / "runs/index.json", registry)
        return BenchmarkRunner(registry, self.gt_root, index, **kwargs)

    def write_dev_assignments(self, labels=(("p1", "Miete"), ("p2", "Betrag"))):
        write_assignments(
            self.root / "assignments/a.assignments.json", form_id="a",
            source_sha=SHA_DEV,
            assignments=[assignment(field_id, label, observation_id=f"o{index}")
                         for index, (field_id, label) in enumerate(labels)])

    def test_a_runs_and_b_and_c_are_not_run_without_inputs(self):
        outcome = self.runner().run(("A", "B", "C", "D"))
        a = outcome["variants"]["A"]["forms"][0]
        self.assertEqual(a["status"], "RUN")
        self.assertEqual(a["metrics"]["labels"]["accuracy"]["numerator"], 1)
        self.assertEqual(a["metrics"]["labels"]["accuracy"]["denominator"], 2)
        self.assertEqual(outcome["variants"]["B"]["forms"][0]["status"], "NOT_RUN")
        self.assertIn("assignments.json",
                      outcome["variants"]["B"]["forms"][0]["missingInput"])
        self.assertEqual(outcome["variants"]["C"]["forms"][0]["status"], "NOT_RUN")
        self.assertEqual(outcome["variants"]["D"]["forms"][0]["status"], "RUN")
        self.assertEqual(outcome["selection"]["selected"], [])

    def test_b_relabels_and_improves_on_development(self):
        self.write_dev_assignments()
        outcome = self.runner(assignment_dir=self.root / "assignments").run(
            ("A", "B", "D"))
        a = outcome["variants"]["A"]["forms"][0]["metrics"]["labels"]
        b = outcome["variants"]["B"]["forms"][0]["metrics"]["labels"]
        self.assertEqual(a["accuracy"]["numerator"], 1)
        self.assertEqual(b["accuracy"]["numerator"], 2)
        self.assertEqual(b["endToEndRecall"]["numerator"], 2)
        self.assertTrue(outcome["selection"]["bEligible"])
        self.assertEqual(outcome["selection"]["selected"], ["B"])
        self.assertEqual(outcome["selection"]["bDevelopmentFormsChecked"], ["a"])
        d = outcome["variants"]["D"]["forms"][0]["metrics"]["labels"]
        self.assertEqual(d["accuracy"]["numerator"], 2)
        self.assertEqual(outcome["variants"]["B"]["forms"][0]["assignment"]["applied"], 2)

    def test_b_unresolved_status_clears_the_claim(self):
        self.write_dev_assignments(labels=(("p1", "Miete"), ("p2", None)))
        write_assignments(
            self.root / "assignments/a.assignments.json", form_id="a",
            source_sha=SHA_DEV,
            assignments=[assignment("p1", "Miete", observation_id="o1"),
                         assignment("p2", None, status="unresolved",
                                    observation_id="o2")])
        outcome = self.runner(assignment_dir=self.root / "assignments").run(("B",))
        metrics = outcome["variants"]["B"]["forms"][0]["metrics"]["labels"]
        self.assertEqual(metrics["accuracy"]["numerator"], 1)
        self.assertEqual(metrics["accuracy"]["denominator"], 2)
        self.assertEqual(outcome["variants"]["B"]["forms"][0]["assignment"]["unresolved"], 1)

    def test_b_unknown_field_id_is_reported_not_guessed(self):
        write_assignments(
            self.root / "assignments/a.assignments.json", form_id="a",
            source_sha=SHA_DEV,
            assignments=[assignment("ghost", "Miete")])
        outcome = self.runner(assignment_dir=self.root / "assignments").run(("B",))
        block = outcome["variants"]["B"]["forms"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertEqual(block["missingInput"], "assignment-input")
        self.assertIn("unknown field", block["detail"])

    def test_selection_ignores_validation_only_wins(self):
        write_assignments(
            self.root / "assignments/v.assignments.json", form_id="v",
            source_sha=SHA_VAL,
            assignments=[assignment("q1", "Datum"), assignment("q2", "Ort")])
        outcome = self.runner(assignment_dir=self.root / "assignments").run(
            ("A", "B", "D"))
        self.assertFalse(outcome["selection"]["bEligible"])
        self.assertEqual(outcome["selection"]["selected"], [])
        d_validation = [form for form in outcome["variants"]["D"]["forms"]
                        if form["formId"] == "v"][0]
        self.assertEqual(
            d_validation["metrics"]["labels"]["accuracy"]["numerator"], 1)

    def test_c_proxy_runs_and_is_selected_on_development(self):
        write_preprocess(self.root / "preprocess/a.preprocess.json", form_id="a",
                         source_sha=SHA_DEV,
                         pages=[proxy_page(0, 0.5, 0.9)])
        outcome = self.runner(preprocess_dir=self.root / "preprocess").run(
            ("A", "C", "D"))
        c = outcome["variants"]["C"]["forms"][0]
        self.assertEqual(c["status"], "RUN")
        self.assertEqual(c["proxy"]["selectedTransforms"], ["flatten"])
        self.assertTrue(c["proxy"]["improvedOverIdentity"])
        self.assertNotIn("metrics", c)
        self.assertTrue(outcome["selection"]["cEligible"])
        self.assertIn("C", outcome["selection"]["selected"])
        self.assertEqual(outcome["variants"]["C"]["aggregate"]["kind"], "PROXY")
        self.assertNotIn("labels", outcome["variants"]["C"]["aggregate"])
        d = outcome["variants"]["D"]["forms"][0]
        self.assertEqual(d["status"], "RUN")
        self.assertIn("C is proxy-only", d["detail"])

    def test_c_rejects_android_evidence_claims(self):
        write_preprocess(self.root / "preprocess/a.preprocess.json", form_id="a",
                         source_sha=SHA_DEV, pages=[proxy_page(0, 0.5, 0.9)],
                         evidence_class="EMULATOR")
        outcome = self.runner(preprocess_dir=self.root / "preprocess").run(("C",))
        block = outcome["variants"]["C"]["forms"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertIn("PROXY", block["detail"])

    def test_assignment_payload_contract_validation(self):
        base = {
            "schemaVersion": 1, "kind": "rec-opt-assignment-output",
            "engine": {"name": "unit", "version": "1"},
            "formId": "a", "sourceSha256": SHA_DEV,
            "textSource": "pdf-text-layer",
            "assignments": [assignment("p1", "Miete")],
        }
        parsed = parse_assignment_payload(base, path_label="x")
        self.assertEqual(parsed.by_field()["p1"].label_text, "Miete")
        self.assertEqual(parsed.text_source, "pdf-text-layer")
        shared = json.loads(json.dumps(base))
        shared["assignments"] = [
            assignment("p1", "Geschlecht", observation_id="header"),
            assignment("p2", "Geschlecht", observation_id="header"),
        ]
        shared_parsed = parse_assignment_payload(shared, path_label="x")
        self.assertEqual(shared_parsed.by_field()["p1"].observation_id, "header")
        self.assertEqual(shared_parsed.by_field()["p2"].observation_id, "header")
        cases = []
        duplicate_assignment = json.loads(json.dumps(base))
        duplicate_assignment["assignments"] = [
            {**assignment("p1", "Miete"), "assignmentId": "a1"},
            {**assignment("p2", "Miete"), "assignmentId": "a1"},
        ]
        cases.append(duplicate_assignment)
        missing = json.loads(json.dumps(base))
        missing["assignments"][0]["labelText"] = None
        cases.append(missing)
        duplicate = json.loads(json.dumps(base))
        duplicate["assignments"].append(assignment("p1", "Miete", observation_id="o2"))
        cases.append(duplicate)
        bad_status = json.loads(json.dumps(base))
        bad_status["assignments"][0]["status"] = "maybe"
        cases.append(bad_status)
        for payload in cases:
            with self.assertRaises(InputError):
                parse_assignment_payload(payload, path_label="x")

    def test_preprocess_payload_rejects_ocr_metric_claims(self):
        payload = {
            "schemaVersion": 1, "kind": "rec-opt-preprocess-report",
            "evidenceClass": "PROXY", "formId": "a", "sourceSha256": SHA_DEV,
            "pages": [{"pageIndex": 0, "transforms": [
                {"id": "identity", "metrics": {"lineF1": 0.5, "ocrCer": 0.1}},
                {"id": "flatten", "metrics": {"lineF1": 0.8}, "selected": True},
            ]}],
        }
        from recognition_optimizer.benchmark.registry import DatasetEntry
        entry = DatasetEntry(
            form_id="a", family="devfam", split="development", source_sha256=SHA_DEV,
            gt_relpath="development/a.json", gt_sha256="0" * 64, page_count=1,
            field_count=2, label_required_count=2)
        with self.assertRaises(InputError):
            parse_preprocess_payload(payload, path_label="x", entry=entry)

    def test_missing_run_is_not_run_not_guessed(self):
        (self.root / "runs/a.json").unlink()
        index = load_run_index(self.root / "runs/index.json", build_registry(
            self.root / "manifest.json", self.gt_root), allow_missing=True)
        self.assertEqual(len(index.mismatches), 1)
        self.assertEqual(index.mismatches[0].reason, "missing-run")
        outcome = BenchmarkRunner(
            build_registry(self.root / "manifest.json", self.gt_root),
            self.gt_root, index).run(("A",))
        block = [form for form in outcome["variants"]["A"]["forms"]
                 if form["formId"] == "a"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertEqual(block["missingInput"], "run-index")

    def test_wrong_embedded_source_sha_is_not_run(self):
        write_run(self.root / "runs/a.json", form_id="a", family="devfam",
                  split="development", source_sha=SHA_VAL,
                  suggestions=[suggestion("p1", 0, rect(10, 10, 100, 12),
                                          label="Kaltmiete")])
        outcome = self.runner().run(("A",))
        block = [form for form in outcome["variants"]["A"]["forms"]
                 if form["formId"] == "a"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertEqual(block["missingInput"], "source-sha")

    def test_edition_mismatch_is_excluded_and_never_scored(self):
        index_path = self.root / "runs/index.json"
        payload = json.loads(index_path.read_text(encoding="utf-8"))
        payload["runs"].pop("a")
        payload["excluded"] = [{
            "formId": "a", "variant": "A", "pathLabel": "t403-print.json",
            "sourceSha256": "9" * 64, "reason": "edition-mismatch",
            "note": "print fixture, not the corpus edition"}]
        index_path.write_text(json.dumps(payload), encoding="utf-8")
        registry = build_registry(self.root / "manifest.json", self.gt_root)
        index = load_run_index(index_path, registry)
        self.assertEqual(len(index.mismatches), 1)
        self.assertEqual(index.mismatches[0].reason, "edition-mismatch")
        outcome = BenchmarkRunner(registry, self.gt_root, index).run(("A",))
        self.assertEqual(outcome["runIndex"]["excluded"][0]["reason"],
                         "edition-mismatch")
        block = [form for form in outcome["variants"]["A"]["forms"]
                 if form["formId"] == "a"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertEqual(block["missingInput"], "run-index")

    def test_holdout_wins_are_never_used_for_selection(self):
        write_assignments(
            self.root / "assignments/h.assignments.json", form_id="h",
            source_sha=SHA_HOLD,
            assignments=[assignment("r1", "Kennzeichen"),
                         assignment("r2", "Stelle")])
        outcome = self.runner(assignment_dir=self.root / "assignments").run(
            ("A", "B", "D"))
        self.assertFalse(outcome["selection"]["bEligible"])
        self.assertEqual(outcome["selection"]["selected"], [])
        self.assertEqual(outcome["selection"]["selectionSplits"], ["development"])
        self.assertFalse(outcome["selection"]["holdoutConsulted"])
        holdout = [form for form in outcome["variants"]["B"]["forms"]
                   if form["formId"] == "h"][0]
        self.assertEqual(holdout["metrics"]["labels"]["accuracy"]["numerator"], 2)
        d_holdout = [form for form in outcome["variants"]["D"]["forms"]
                     if form["formId"] == "h"][0]
        self.assertEqual(
            d_holdout["metrics"]["labels"]["accuracy"]["numerator"], 1)

    def test_invalid_assignment_status_is_reported_not_applied(self):
        write_assignments(
            self.root / "assignments/a.assignments.json", form_id="a",
            source_sha=SHA_DEV,
            assignments=[assignment("p1", "Miete", status="maybe")])
        outcome = self.runner(assignment_dir=self.root / "assignments").run(("B",))
        block = [form for form in outcome["variants"]["B"]["forms"]
                 if form["formId"] == "a"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertEqual(block["missingInput"], "assignment-input")
        self.assertIn("status", block["detail"])

    def test_preprocess_android_metric_claim_is_rejected(self):
        write_preprocess(
            self.root / "preprocess/a.preprocess.json", form_id="a",
            source_sha=SHA_DEV,
            pages=[{"pageIndex": 0, "transforms": [
                {"id": "identity", "metrics": {"lineF1": 0.5}},
                {"id": "flatten", "metrics": {"lineF1": 0.8,
                                              "androidOcrCer": 0.01},
                 "selected": True},
            ]}])
        outcome = self.runner(preprocess_dir=self.root / "preprocess").run(("C",))
        block = [form for form in outcome["variants"]["C"]["forms"]
                 if form["formId"] == "a"][0]
        self.assertEqual(block["status"], "NOT_RUN")
        self.assertEqual(block["missingInput"], "preprocess-input")
        self.assertIn("Android", block["detail"])

    def test_compositions_are_distinguishable_and_do_not_change_labels(self):
        self.write_dev_assignments()
        write_preprocess(self.root / "preprocess/a.preprocess.json", form_id="a",
                         source_sha=SHA_DEV,
                         pages=[proxy_page(0, 0.5, 0.9)])
        outcome = self.runner(
            assignment_dir=self.root / "assignments",
            preprocess_dir=self.root / "preprocess").run(
                ("A", "B", "C", "AB", "AC", "ABC"))
        variants = outcome["variants"]
        self.assertEqual(variants["AB"]["composition"]["components"], ["A", "B"])
        self.assertEqual(variants["AC"]["composition"]["components"], ["A", "C"])
        self.assertEqual(variants["ABC"]["composition"]["components"],
                         ["A", "B", "C"])
        ab = [form for form in variants["AB"]["forms"] if form["formId"] == "a"][0]
        b = [form for form in variants["B"]["forms"] if form["formId"] == "a"][0]
        ac = [form for form in variants["AC"]["forms"] if form["formId"] == "a"][0]
        a = [form for form in variants["A"]["forms"] if form["formId"] == "a"][0]
        abc = [form for form in variants["ABC"]["forms"] if form["formId"] == "a"][0]
        self.assertEqual(ab["metrics"], b["metrics"])
        self.assertEqual(ab["equivalentTo"], "B")
        self.assertEqual(ac["metrics"], a["metrics"])
        self.assertIsNotNone(ac["proxy"])
        self.assertEqual(abc["metrics"], b["metrics"])
        self.assertIsNotNone(abc["proxy"])
        self.assertEqual(variants["C"]["aggregate"]["kind"], "PROXY")
        self.assertEqual(variants["AC"]["aggregate"]["proxy"]["kind"], "PROXY")

    def test_apply_assignments_rejects_unknown_fields(self):
        prediction = load_prediction_run(self.root / "runs/a.json").predictions
        output = AssignmentOutput(
            path_label="x", engine_name="unit", engine_version="1", form_id="a",
            source_sha256=SHA_DEV,
            assignments=[AssignmentEntry(None, "ghost", "Miete", "assigned", 1.0)])
        with self.assertRaises(InputError):
            apply_assignments(prediction, output)


if __name__ == "__main__":
    unittest.main()
