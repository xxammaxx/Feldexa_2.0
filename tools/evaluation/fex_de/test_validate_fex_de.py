#!/usr/bin/env python3
"""Tests for tools/evaluation/fex_de/validate_fex_de.py.

The tests cover the repository catalogs and the cross-field policy that a
plain JSON Schema cannot express. Every mutation is applied to a deep copy of
a minimal valid fixture, so no test depends on the order of another.

Run:
  python3 tools/evaluation/fex_de/test_validate_fex_de.py
  python3 -m unittest tools.evaluation.fex_de.test_validate_fex_de
"""

from __future__ import annotations

import contextlib
import copy
import io
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import validate_fex_de as validator  # noqa: E402


def base_source():
    return {
        "sourceId": "test-source",
        "title": "Test source",
        "shortTitle": "Test",
        "publisher": "Test publisher",
        "documentType": "test-standard",
        "edition": "1",
        "version": "2020-01",
        "validity": {
            "status": "current",
            "validFrom": "2020-01",
            "validTo": None,
            "lastConfirmed": None,
            "supersedes": [],
            "supersededBy": None,
        },
        "scope": "Test scope",
        "authorityLevel": "TECHNICAL_STANDARD",
        "jurisdiction": "DE",
        "language": "de",
        "location": {
            "url": "https://example.test/source",
            "section": "section 1",
            "accessedAt": "2026-12-03",
            "accessStatus": "full_text",
        },
        "relevance": {"summary": "Test relevance", "slices": ["01"]},
        "access": {
            "status": "full_text",
            "method": "HTTPS GET",
            "fullTextInspected": True,
            "note": "Inspected.",
        },
        "legalEffect": "None.",
        "notes": "",
    }


def hypothesis_source():
    source = base_source()
    source.update(
        {
            "sourceId": "test-hypothesis",
            "title": "Test hypothesis source",
            "shortTitle": "Test hypothesis",
            "documentType": "internal-hypothesis",
            "authorityLevel": "ENGINEERING_HYPOTHESIS",
            "location": {
                "url": "internal://test",
                "section": "section 1",
                "accessedAt": "2026-12-03",
                "accessStatus": "internal",
            },
            "access": {
                "status": "internal",
                "method": "Repository inspection",
                "fullTextInspected": True,
                "note": "Internal.",
            },
        }
    )
    return source


def base_rule():
    return {
        "ruleId": "fex-de.test.rule",
        "sourceId": "test-source",
        "sourceVersion": "2020-01",
        "sourceLocation": "section 1",
        "authorityLevel": "TECHNICAL_STANDARD",
        "applicability": {"scope": "page"},
        "unit": "mm",
        "nominalValue": 1.0,
        "lowerTolerance": 0.0,
        "upperTolerance": 0.0,
        "evidenceWeight": 1.0,
        "validationStatus": "verified_source",
        "corpusVersion": None,
        "hardGate": False,
        "rationale": "Test rationale.",
    }


def base_hypothesis():
    return {
        "ruleId": "fex-de.hypothesis.test",
        "sourceId": "test-hypothesis",
        "sourceVersion": "2020-01",
        "sourceLocation": "section 1",
        "authorityLevel": "ENGINEERING_HYPOTHESIS",
        "applicability": {"scope": "field"},
        "unit": "pt",
        "nominalValue": 1.0,
        "lowerTolerance": None,
        "upperTolerance": None,
        "evidenceWeight": 0.2,
        "validationStatus": "hypothesis",
        "corpusVersion": None,
        "hardGate": False,
        "rationale": "Test hypothesis.",
    }


def sources_catalog(*sources):
    return {
        "schemaVersion": "1.0.0",
        "catalogId": "fex-de-sources",
        "generatedAt": "2026-12-03",
        "accessDate": "2026-12-03",
        "sources": list(sources),
    }


def rules_catalog(rules, hypotheses=None):
    return {
        "schemaVersion": "1.0.0",
        "catalogId": "fex-de-rules",
        "generatedAt": "2026-12-03",
        "ruleSetVersion": "0.1.0",
        "rules": list(rules),
        "hypotheses": list(hypotheses or []),
    }


def source_map(*sources):
    return {source["sourceId"]: source for source in sources}


class RepositoryCatalogTests(unittest.TestCase):
    def test_repository_sources_are_valid(self):
        catalog = validator.load_catalog(validator.DEFAULT_SOURCES)
        self.assertEqual(validator.validate_sources(catalog), [])

    def test_repository_rules_are_valid(self):
        sources = validator.load_catalog(validator.DEFAULT_SOURCES)
        rules = validator.load_catalog(validator.DEFAULT_RULES)
        errors = validator.validate_rules(rules, source_map(*sources["sources"]))
        self.assertEqual(errors, [])

    def test_repository_has_verified_rules_and_hypotheses(self):
        rules = validator.load_catalog(validator.DEFAULT_RULES)
        self.assertGreater(len(rules["rules"]), 0)
        self.assertGreater(len(rules["hypotheses"]), 0)

    def test_schema_files_are_json_schema_documents(self):
        for name in ("sources.schema.json", "rules.schema.json"):
            path = pathlib.Path(validator.__file__).resolve().parent / "schema" / name
            schema = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(
                schema["$schema"],
                "https://json-schema.org/draft/2020-12/schema",
            )
            self.assertIn("$defs", schema)

    def test_schemas_match_validator_policy_sets(self):
        root = pathlib.Path(validator.__file__).resolve().parent / "schema"
        sources_schema = json.loads(
            (root / "sources.schema.json").read_text(encoding="utf-8")
        )
        rules_schema = json.loads(
            (root / "rules.schema.json").read_text(encoding="utf-8")
        )
        self.assertEqual(
            set(sources_schema["$defs"]["source"]["required"]),
            set(validator.SOURCE_REQUIRED),
        )
        self.assertEqual(
            set(rules_schema["$defs"]["rule"]["required"]),
            set(validator.RULE_REQUIRED),
        )
        self.assertEqual(
            set(sources_schema["$defs"]["authorityLevel"]["enum"]),
            set(validator.AUTHORITY_LEVELS),
        )
        self.assertEqual(
            set(sources_schema["$defs"]["accessStatus"]["enum"]),
            set(validator.ACCESS_STATUSES),
        )
        self.assertEqual(
            set(rules_schema["$defs"]["rule"]["properties"]["validationStatus"]["enum"]),
            set(validator.ALL_RULE_STATUSES),
        )
        self.assertEqual(
            set(
                rules_schema["$defs"]["rule"]["properties"]["hardGateKind"]["enum"]
            ),
            set(validator.HARD_GATE_KINDS),
        )


class SourceValidationTests(unittest.TestCase):
    def test_unknown_authority_level_is_rejected(self):
        source = base_source()
        source["authorityLevel"] = "MADE_UP"
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("authorityLevel" in error for error in errors))

    def test_duplicate_source_id_is_rejected(self):
        source = base_source()
        errors = validator.validate_sources(sources_catalog(source, copy.deepcopy(source)))
        self.assertTrue(any("duplicate source id" in error for error in errors))

    def test_missing_required_source_field_is_rejected(self):
        source = base_source()
        del source["scope"]
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("scope" in error and "required" in error for error in errors))

    def test_location_access_status_must_match_access_status(self):
        source = base_source()
        source["location"]["accessStatus"] = "blocked"
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("location.accessStatus" in error for error in errors))

    def test_full_text_requires_inspected_flag(self):
        source = base_source()
        source["access"]["fullTextInspected"] = False
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("fullTextInspected" in error for error in errors))

    def test_blocked_source_cannot_claim_inspected_full_text(self):
        source = base_source()
        source["location"]["accessStatus"] = "blocked"
        source["access"]["status"] = "blocked"
        source["access"]["fullTextInspected"] = True
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("blocked" in error for error in errors))

    def test_invalid_enum_type_reports_error_without_crashing(self):
        source = base_source()
        source["authorityLevel"] = []
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("authorityLevel" in error for error in errors))

    def test_metadata_only_cannot_claim_full_text_inspection(self):
        source = base_source()
        source["location"]["accessStatus"] = "metadata_only"
        source["access"]["status"] = "metadata_only"
        source["access"]["fullTextInspected"] = True
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("fullTextInspected" in error for error in errors))

    def test_abstract_only_cannot_claim_full_text_inspection(self):
        source = base_source()
        source["location"]["accessStatus"] = "abstract_only"
        source["access"]["status"] = "abstract_only"
        source["access"]["fullTextInspected"] = True
        errors = validator.validate_sources(sources_catalog(source))
        self.assertTrue(any("fullTextInspected" in error for error in errors))


class RuleValidationTests(unittest.TestCase):
    def assert_valid(self, rule, sources=None):
        sources = sources or [base_source()]
        errors = validator.validate_rules(rules_catalog([rule]), source_map(*sources))
        self.assertEqual(errors, [])

    def assert_invalid(self, rule, needle, sources=None):
        sources = sources or [base_source()]
        errors = validator.validate_rules(rules_catalog([rule]), source_map(*sources))
        self.assertTrue(
            any(needle in error for error in errors),
            msg=f"expected {needle!r} in {errors!r}",
        )

    def test_minimal_verified_rule_is_valid(self):
        self.assert_valid(base_rule())

    def test_unknown_source_is_rejected(self):
        rule = base_rule()
        rule["sourceId"] = "missing-source"
        self.assert_invalid(rule, "unknown source")

    def test_source_version_must_match_catalog(self):
        rule = base_rule()
        rule["sourceVersion"] = "2021-01"
        self.assert_invalid(rule, "source.version")

    def test_rule_authority_must_match_source(self):
        rule = base_rule()
        rule["authorityLevel"] = "ADMINISTRATIVE_GUIDELINE"
        self.assert_invalid(rule, "source authority")

    def test_verified_source_requires_inspected_full_text(self):
        source = base_source()
        source["location"]["accessStatus"] = "metadata_only"
        source["access"]["status"] = "metadata_only"
        source["access"]["fullTextInspected"] = False
        self.assert_invalid(
            base_rule(),
            "verified_source requires",
            sources=[source],
        )

    def test_verified_secondary_requires_corroboration(self):
        source = base_source()
        source["location"]["accessStatus"] = "abstract_only"
        source["access"]["status"] = "abstract_only"
        source["access"]["fullTextInspected"] = False
        rule = base_rule()
        rule["validationStatus"] = "verified_secondary"
        self.assert_invalid(rule, "corroborating", sources=[source])

    def test_verified_secondary_with_corroboration_is_valid(self):
        source = base_source()
        source["location"]["accessStatus"] = "abstract_only"
        source["access"]["status"] = "abstract_only"
        source["access"]["fullTextInspected"] = False
        rule = base_rule()
        rule["validationStatus"] = "verified_secondary"
        rule["corroboratingSources"] = ["https://example.test/corroboration"]
        errors = validator.validate_rules(
            rules_catalog([rule]), source_map(source)
        )
        self.assertEqual(errors, [])

    def test_derived_verified_requires_inputs(self):
        rule = base_rule()
        rule["validationStatus"] = "derived_verified"
        self.assert_invalid(rule, "derivedFrom")

    def test_corpus_validated_requires_corpus_version(self):
        rule = base_rule()
        rule["validationStatus"] = "corpus_validated"
        self.assert_invalid(rule, "corpusVersion")

    def test_numeric_tolerance_order_is_enforced(self):
        rule = base_rule()
        rule["lowerTolerance"] = 1.0
        rule["upperTolerance"] = -1.0
        self.assert_invalid(rule, "upperTolerance")

    def test_string_nominal_requires_null_tolerances(self):
        rule = base_rule()
        rule["nominalValue"] = "A4_portrait"
        rule["lowerTolerance"] = 0.0
        rule["upperTolerance"] = 0.0
        self.assert_invalid(rule, "must be null")

    def test_duplicate_rule_id_is_rejected(self):
        rule = base_rule()
        errors = validator.validate_rules(
            rules_catalog([rule, copy.deepcopy(rule)]), source_map(base_source())
        )
        self.assertTrue(any("duplicate rule id" in error for error in errors))

    def test_missing_rule_source_version_reports_error_without_crashing(self):
        rule = base_rule()
        del rule["sourceVersion"]
        self.assert_invalid(rule, "sourceVersion")

    def test_missing_rule_rationale_is_rejected(self):
        rule = base_rule()
        del rule["rationale"]
        self.assert_invalid(rule, "rationale")

    def test_invalid_rule_evidence_weight_reports_error_without_crashing(self):
        rule = base_rule()
        rule["evidenceWeight"] = "high"
        self.assert_invalid(rule, "evidenceWeight")

    def test_invalid_rule_source_location_reports_error_without_crashing(self):
        rule = base_rule()
        rule["sourceLocation"] = None
        self.assert_invalid(rule, "sourceLocation")

    def test_invalid_rule_nominal_value_reports_error_without_crashing(self):
        rule = base_rule()
        rule["nominalValue"] = None
        self.assert_invalid(rule, "nominalValue")

    def test_non_object_rule_entry_is_rejected_without_crashing(self):
        errors = validator.validate_rules(
            rules_catalog([[]]), source_map(base_source())
        )
        self.assertTrue(errors)

    def test_derived_rule_inputs_must_resolve(self):
        rule = base_rule()
        rule["validationStatus"] = "derived_verified"
        rule["derivedFrom"] = ["missing-source"]
        self.assert_invalid(rule, "unknown input source")

    def test_verified_rule_must_not_claim_corpus_version(self):
        rule = base_rule()
        rule["corpusVersion"] = "corpus-v1"
        self.assert_invalid(rule, "must be null")

    def test_blocked_source_cannot_back_a_rule(self):
        source = base_source()
        source["location"]["accessStatus"] = "blocked"
        source["access"]["status"] = "blocked"
        source["access"]["fullTextInspected"] = False
        self.assert_invalid(base_rule(), "blocked source", sources=[source])

    def test_hard_gate_requires_verified_full_text(self):
        rule = base_rule()
        rule["validationStatus"] = "verified_secondary"
        rule["corroboratingSources"] = ["https://example.test/corroboration"]
        rule["hardGate"] = True
        rule["hardGateKind"] = "structural_invariant"
        self.assert_invalid(rule, "hardGate")

    def test_hard_gate_on_verified_source_is_valid(self):
        rule = base_rule()
        rule["hardGate"] = True
        rule["hardGateKind"] = "numeric_threshold"
        self.assert_valid(rule)

    def test_hard_gate_requires_kind(self):
        rule = base_rule()
        rule["hardGate"] = True
        self.assert_invalid(rule, "hardGateKind")

    def test_hard_gate_kind_requires_hard_gate(self):
        rule = base_rule()
        rule["hardGateKind"] = "structural_invariant"
        self.assert_invalid(rule, "hardGateKind")

    def test_structural_hard_gate_allows_null_tolerances(self):
        rule = base_rule()
        rule["nominalValue"] = "mediaBox"
        rule["lowerTolerance"] = None
        rule["upperTolerance"] = None
        rule["hardGate"] = True
        rule["hardGateKind"] = "structural_invariant"
        self.assert_valid(rule)

    def test_numeric_threshold_hard_gate_requires_numeric_tolerances(self):
        rule = base_rule()
        rule["nominalValue"] = "mediaBox"
        rule["lowerTolerance"] = None
        rule["upperTolerance"] = None
        rule["hardGate"] = True
        rule["hardGateKind"] = "numeric_threshold"
        self.assert_invalid(rule, "numeric_threshold")


class HypothesisValidationTests(unittest.TestCase):
    def assert_invalid_hypothesis(self, rule, needle):
        errors = validator.validate_rules(
            rules_catalog([], [rule]), source_map(hypothesis_source())
        )
        self.assertTrue(
            any(needle in error for error in errors),
            msg=f"expected {needle!r} in {errors!r}",
        )

    def test_valid_hypothesis(self):
        errors = validator.validate_rules(
            rules_catalog([], [base_hypothesis()]), source_map(hypothesis_source())
        )
        self.assertEqual(errors, [])

    def test_hypothesis_cannot_be_hard_gate(self):
        rule = base_hypothesis()
        rule["hardGate"] = True
        self.assert_invalid_hypothesis(rule, "hard gates")

    def test_hypothesis_id_must_use_prefix(self):
        rule = base_hypothesis()
        rule["ruleId"] = "fex-de.test.hypothesis"
        self.assert_invalid_hypothesis(rule, "hypothesis rule ids")

    def test_hypothesis_must_use_hypothesis_authority(self):
        rule = base_hypothesis()
        rule["authorityLevel"] = "TECHNICAL_STANDARD"
        self.assert_invalid_hypothesis(rule, "ENGINEERING_HYPOTHESIS")

    def test_hypothesis_evidence_weight_is_bounded(self):
        rule = base_hypothesis()
        rule["evidenceWeight"] = 0.8
        self.assert_invalid_hypothesis(rule, "evidenceWeight")

    def test_hypothesis_must_not_claim_corpus_version(self):
        rule = base_hypothesis()
        rule["corpusVersion"] = "corpus-v1"
        self.assert_invalid_hypothesis(rule, "corpus")


class CommandLineTests(unittest.TestCase):
    def test_cli_returns_zero_for_valid_catalogs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            sources_path = root / "sources.json"
            rules_path = root / "rules.json"
            sources_path.write_text(
                json.dumps(sources_catalog(base_source(), hypothesis_source())), encoding="utf-8"
            )
            rules_path.write_text(
                json.dumps(
                    rules_catalog([base_rule()], [base_hypothesis()])
                ),
                encoding="utf-8",
            )
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                code = validator.main(
                    [
                        "--sources",
                        str(sources_path),
                        "--rules",
                        str(rules_path),
                    ]
                )
            self.assertEqual(code, 0)
            self.assertIn("PASS", stdout.getvalue())

    def test_cli_returns_one_for_invalid_catalogs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            sources_path = root / "sources.json"
            rules_path = root / "rules.json"
            source = base_source()
            source["authorityLevel"] = "MADE_UP"
            sources_path.write_text(
                json.dumps(sources_catalog(source)), encoding="utf-8"
            )
            rules_path.write_text(
                json.dumps(rules_catalog([base_rule()])), encoding="utf-8"
            )
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                code = validator.main(
                    [
                        "--sources",
                        str(sources_path),
                        "--rules",
                        str(rules_path),
                    ]
                )
            self.assertEqual(code, 1)
            self.assertIn("FAILED", stderr.getvalue())

    def test_cli_returns_two_for_invalid_json(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            sources_path = root / "sources.json"
            rules_path = root / "rules.json"
            sources_path.write_text("{not json", encoding="utf-8")
            rules_path.write_text("{}", encoding="utf-8")
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                code = validator.main(
                    [
                        "--sources",
                        str(sources_path),
                        "--rules",
                        str(rules_path),
                    ]
                )
            self.assertEqual(code, 2)
            self.assertIn("ERROR", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
