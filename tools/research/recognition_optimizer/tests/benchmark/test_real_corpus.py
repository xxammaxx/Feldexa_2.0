import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGE_ROOT = Path(__file__).resolve().parents[2]
REPO_ROOT = PACKAGE_ROOT.parents[2]
sys.path.insert(0, str(PACKAGE_ROOT))

from recognition_optimizer.benchmark.registry import (  # noqa: E402
    build_registry, load_run_index,
)
from recognition_optimizer.benchmark.report import (  # noqa: E402
    compare_reference, load_frozen_baseline,
)
from recognition_optimizer.benchmark.runs import load_prediction_run  # noqa: E402
from recognition_optimizer.benchmark.variants import BenchmarkRunner  # noqa: E402

GT_MANIFEST = (REPO_ROOT / "specs" / "001-scanned-form-workflow" / "reports"
               / "artifacts" / "2026-12-04-fex-de-gt" / "manifest.json")
REPORTS_ROOT = os.environ.get("REC_OPT_REPORTS_ROOT")
SMOKE = (Path(REPORTS_ROOT) / "fex-de" / "corpus" / "2026-12-04-smoke-2forms-r2"
         if REPORTS_ROOT else None)
T403 = (Path(REPORTS_ROOT) / "t403" / "run-20261204-label-words-r2"
        if REPORTS_ROOT else None)


@unittest.skipUnless(
    REPORTS_ROOT and SMOKE and T403 and SMOKE.exists() and T403.exists()
    and (SMOKE / "forms" / "wohngeld-bayern-mietzuschuss.json").exists(),
    "host corpus run artifacts are not available")
class RealCorpusTest(unittest.TestCase):
    def test_registry_and_variant_a_reproduce_official_metrics(self):
        registry = build_registry(GT_MANIFEST, GT_MANIFEST.parent)
        self.assertEqual(len(registry.entries), 6)
        self.assertEqual([entry.form_id for entry in registry.selectable_entries()],
                         ["bafoeg-formblatt-1", "buergergeld-anlage-uh1"])
        wohngeld = registry.get("wohngeld-bayern-mietzuschuss")
        self.assertEqual(wohngeld.split, "validation")
        self.assertEqual(wohngeld.field_count, 385)

        smoke = load_prediction_run(
            SMOKE / "forms" / "wohngeld-bayern-mietzuschuss.json")
        self.assertEqual(smoke.source_sha256, wohngeld.source_sha256)
        self.assertEqual(len(smoke.predictions), 333)

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            index_path = root / "index.json"
            index_path.write_text(json.dumps({
                "schemaVersion": 1,
                "runs": {
                    "wohngeld-bayern-mietzuschuss": {
                        "A": {
                            "path": str(SMOKE / "forms"
                                        / "wohngeld-bayern-mietzuschuss.json"),
                            "pathLabel": "wohngeld-bayern-mietzuschuss.json",
                            "sourceSha256": wohngeld.source_sha256,
                            "evidenceClass": "EMULATOR",
                        },
                        "B": {
                            "path": str(T403 / "wohngeld-run.json"),
                            "pathLabel": "wohngeld-run.json",
                            "sourceSha256": "57f4f3f98671a3c659f131cfd6d58abf"
                                            "5eb80a0a2c585ddd575761fe60c21463",
                        },
                    },
                },
            }), encoding="utf-8")
            index = load_run_index(index_path, registry)
            self.assertEqual(len(index.mismatches), 1)
            self.assertEqual(index.mismatches[0].reason, "source-sha-mismatch")
            outcome = BenchmarkRunner(registry, GT_MANIFEST.parent, index).run(("A",))
            form = [item for item in outcome["variants"]["A"]["forms"]
                    if item["formId"] == "wohngeld-bayern-mietzuschuss"][0]
            self.assertEqual(form["status"], "RUN")
            metrics = form["metrics"]
            self.assertEqual(metrics["predictions"]["count"], 333)
            self.assertEqual(metrics["matching"]["matchedPairs"], 224)
            self.assertEqual(metrics["matching"]["unmatchedGt"], 161)
            self.assertEqual(metrics["matching"]["unmatchedPredictions"], 109)
            self.assertEqual(metrics["labels"]["accuracy"]["numerator"], 116)
            self.assertEqual(metrics["labels"]["accuracy"]["denominator"], 217)
            self.assertEqual(metrics["labels"]["coverage"]["numerator"], 215)
            self.assertEqual(metrics["labels"]["coverage"]["denominator"], 224)
            self.assertEqual(metrics["labels"]["endToEndRecall"]["numerator"], 116)
            self.assertEqual(metrics["labels"]["endToEndRecall"]["denominator"], 385)
            self.assertEqual(metrics["labels"]["exactMatch"]["numerator"], 106)
            self.assertEqual(metrics["labels"]["normalizedMatch"]["numerator"], 116)
            self.assertEqual(metrics["types"]["correct"], 170)
            self.assertEqual(metrics["counts"]["fullyCorrect"]["count"], 104)
            self.assertEqual(metrics["detection"]["typeAgnostic"]["fp"], 109)
            self.assertEqual(metrics["ocr"]["status"], "NOT_RUN")

            reference_path = (Path(REPORTS_ROOT) / "fex-de" / "corpus"
                              / "2026-12-04-wg-corpus-metrics-corrected" / "metrics.json")
            if reference_path.exists():
                comparison = compare_reference(
                    outcome["variants"], reference_path,
                    "wohngeld-bayern-mietzuschuss")
                self.assertEqual(comparison["status"], "MATCH", comparison)

    def test_frozen_baseline_reproduces_the_t403_qualification_json(self):
        qualification = json.loads(
            (T403 / "wohngeld-qualification.json").read_text(encoding="utf-8"))
        baseline = load_frozen_baseline()
        run = baseline["run"]
        self.assertEqual(qualification["suggestions"], run["suggestions"])
        self.assertEqual(qualification["labeled"], run["labeled"])
        self.assertEqual(qualification["labels"]["matched"], run["matched"])
        self.assertEqual(qualification["labels"]["mismatched"], run["mismatched"])
        self.assertAlmostEqual(qualification["labels"]["accuracy"],
                               run["labelAccuracy"], places=12)
        self.assertAlmostEqual(qualification["labels"]["coverage"],
                               run["labelCoverage"], places=12)
        self.assertEqual(qualification["checkboxes"]["tp"], run["checkbox"]["tp"])
        self.assertAlmostEqual(qualification["ocrControl"]["cer"], run["cer"],
                               places=12)


if __name__ == "__main__":
    unittest.main()
