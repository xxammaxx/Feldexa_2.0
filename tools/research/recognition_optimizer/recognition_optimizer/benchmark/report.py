"""Deterministic JSON and markdown rendering for the benchmark.

The report contains no timestamps, no host paths and no wall-clock runtime.
Recorded run timing and peak memory come from the immutable prediction
artifacts, so identical inputs produce byte-identical JSON. Rates are rounded
to six decimals next to their exact numerator and denominator.
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from .. import __version__
from .registry import DatasetRegistry
from .runs import InputError

FROZEN_BASELINE = Path(__file__).with_name("data") / "frozen_baseline.json"
REPORT_VARIANTS = ("A", "B", "C", "D", "AB", "AC", "ABC")
PROXY_ONLY_VARIANTS = ("C",)


def load_frozen_baseline(path: str | Path | None = None) -> dict[str, Any]:
    source = Path(path) if path is not None else FROZEN_BASELINE
    try:
        data = json.loads(source.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise InputError(f"frozen baseline not found: {source.name}") from error
    except json.JSONDecodeError as error:
        raise InputError(f"frozen baseline is not JSON: {source.name}") from error
    if not isinstance(data, dict) or data.get("kind") != "rec-opt-frozen-baseline":
        raise InputError("frozen baseline kind must be rec-opt-frozen-baseline")
    if data.get("schemaVersion") != 1:
        raise InputError("frozen baseline schemaVersion must be 1")
    return data


def _rate_matches(expected: dict[str, Any], actual: dict[str, Any]) -> bool:
    return (expected.get("numerator") == actual.get("numerator")
            and expected.get("denominator") == actual.get("denominator"))


def compare_reference(report_variants: dict[str, Any], reference_path: str | Path,
                      form_id: str) -> dict[str, Any]:
    """Compare variant A on one form with an official field_metrics JSON."""
    reference = json.loads(Path(reference_path).read_text(encoding="utf-8"))
    form = None
    for candidate in report_variants.get("A", {}).get("forms", []):
        if candidate.get("formId") == form_id and candidate.get("status") == "RUN":
            form = candidate
            break
    checks: list[dict[str, Any]] = []
    if form is None:
        return {"status": "NOT_CHECKED", "reason": f"variant A has no run for {form_id}",
                "checks": checks, "referencePathLabel": Path(reference_path).name}
    metrics = form["metrics"]
    ref_labels = reference["labels"]
    ref_counts = reference["counts"]
    ref_detection = reference["detection"]["typeAgnostic"]
    pairs = (
        ("matching.matchedPairs", reference["matching"]["matchedPairs"],
         metrics["matching"]["matchedPairs"]),
        ("matching.unmatchedGt", reference["matching"]["unmatchedGt"],
         metrics["matching"]["unmatchedGt"]),
        ("labels.accuracy", ref_labels["accuracy"], metrics["labels"]["accuracy"]),
        ("labels.coverage", ref_labels["coverage"], metrics["labels"]["coverage"]),
        ("labels.endToEndRecall", ref_labels["endToEndRecall"],
         metrics["labels"]["endToEndRecall"]),
        ("labels.precision", ref_labels["precision"], metrics["labels"]["precision"]),
        ("labels.exactMatch", ref_labels["exactMatch"], metrics["labels"]["exactMatch"]),
        ("labels.normalizedMatch", ref_labels["normalizedMatch"],
         metrics["labels"]["normalizedMatch"]),
        ("detection.typeAgnostic", ref_detection, metrics["detection"]["typeAgnostic"]),
        ("counts.fullyCorrect", ref_counts["fullyCorrect"],
         metrics["counts"]["fullyCorrect"]),
        ("types.accuracy", reference["types"]["accuracy"], metrics["types"]["accuracy"]),
    )
    for name, expected, actual in pairs:
        if isinstance(expected, dict) and "numerator" in expected:
            match = _rate_matches(expected, actual)
            checks.append({"name": name, "expected": _rate_summary(expected),
                           "actual": _rate_summary(actual), "match": match})
        elif isinstance(expected, dict) and "tp" in expected:
            match = all(expected[key] == actual[key] for key in ("tp", "fp", "fn"))
            checks.append({"name": name,
                           "expected": {key: expected[key] for key in ("tp", "fp", "fn")},
                           "actual": {key: actual[key] for key in ("tp", "fp", "fn")},
                           "match": match})
        elif isinstance(expected, dict) and "count" in expected:
            match = (expected["count"] == actual["count"]
                     and expected["denominator"] == actual["denominator"])
            checks.append({"name": name,
                           "expected": {"count": expected["count"],
                                        "denominator": expected["denominator"]},
                           "actual": {"count": actual["count"],
                                      "denominator": actual["denominator"]},
                           "match": match})
        else:
            match = expected == actual
            checks.append({"name": name, "expected": expected, "actual": actual,
                           "match": match})
    status = "MATCH" if checks and all(item["match"] for item in checks) else "MISMATCH"
    return {"status": status, "formId": form_id, "checks": checks,
            "referencePathLabel": Path(reference_path).name}


def _rate_summary(value: dict[str, Any]) -> dict[str, Any]:
    return {"numerator": value.get("numerator"),
            "denominator": value.get("denominator")}


def build_report(*, registry: DatasetRegistry, outcome: dict[str, Any],
                 frozen_baseline: dict[str, Any],
                 reference: dict[str, Any] | None = None,
                 tool_version: str | None = None,
                 task: str = "REC-OPT-BENCHMARK") -> dict[str, Any]:
    variants = outcome["variants"]
    comparability: list[dict[str, Any]] = []

    def add(item: str, status: str, reason: str) -> None:
        comparability.append({"item": item, "status": status, "reason": reason})

    if reference is not None:
        add("A vs official field_metrics on corpus Wohngeld",
            reference["status"],
            "same prediction file, same corpus GT, same matching semantics"
            if reference["status"] == "MATCH" else
            "values differ; see reference.checks")
    add("A vs frozen T403 label-words baseline", "REFERENCE_ONLY",
        "the frozen run uses the T403 print fixture 57f4f3..., not the corpus "
        "edition 35a760...; its scorer is wohngeld_qualification.dart, not field_metrics")
    def _assignment_summary(block: dict[str, Any]) -> str:
        sources = sorted({
            str(form["assignment"].get("textSource"))
            for form in block["forms"]
            if form.get("status") == "RUN" and form.get("assignment")
            and form["assignment"].get("textSource")})
        engines = sorted({
            f"{form['assignment'].get('engine')}@"
            f"{form['assignment'].get('engineVersion')}"
            for form in block["forms"]
            if form.get("status") == "RUN" and form.get("assignment")})
        return ("A detections relabelled by "
                + (", ".join(engines) or "an external engine")
                + "; text source: " + (", ".join(sources) or "unspecified"))

    for name, label in (("B", "B isolated (Python global assignment)"),
                        ("C", "C isolated (pre-processing proxy)"),
                        ("AB", "A+B (A detections + B labels)"),
                        ("AC", "A+C (A field metrics + C proxy)"),
                        ("ABC", "A+B+C (B labels + C proxy)"),
                        ("D", "D (development-selected combination)")):
        block = variants.get(name)
        if block is None:
            add(label, "NOT_REQUESTED", "variant not requested")
        elif block.get("status") == "RUN":
            if name == "C":
                add(label, "PROXY_ONLY",
                    "C emits geometric proxy metrics only; no OCR or field metrics")
            elif name in ("B", "AB"):
                add(label, "RUN", _assignment_summary(block))
            elif name == "AC":
                add(label, "RUN", "A field metrics unchanged; C proxy attached")
            elif name == "ABC":
                add(label, "RUN", _assignment_summary(block)
                    + "; C proxy attached without changing labels")
            else:
                add(label, "RUN",
                    "development-selected combination; components: "
                    + ",".join(block.get("composition", {}).get("components", [])))
        else:
            missing_values = [value for value in block["aggregate"]["missingInputs"]
                              if value not in ("variant-A", "run-index", "source-sha")]
            missing = ", ".join(missing_values) or "no assignment/preprocess artifact"
            add(label, "NOT_RUN", missing)

    selection = outcome.get("selection")
    if selection:
        add("holdout isolation", "ENFORCED",
            "variant selection reads development forms only; holdout is report-only")
        add("development selection", "RUN" if selection["selected"] else "NO_IMPROVEMENT",
            "selected variants: " + (", ".join(selection["selected"]) or "none"))

    a_forms = variants.get("A", {}).get("forms", [])
    a_run = [form["formId"] for form in a_forms if form.get("status") == "RUN"]
    a_missing = [form["formId"] for form in a_forms if form.get("status") != "RUN"]
    development_missing = [entry.form_id for entry in registry.selectable_entries()
                           if entry.form_id not in a_run]
    other_missing = sorted(set(a_missing) - set(development_missing))
    missing_inputs: dict[str, list[str]] = {}
    for name in ("B", "C", "AB", "AC", "ABC"):
        block = variants.get(name)
        if block is not None:
            missing_inputs[name] = block["aggregate"]["missingInputs"]
    limitations = [
        f"Production run artifacts exist for {len(a_run)} of "
        f"{len(registry.entries)} registry forms. Development forms without a run: "
        + (", ".join(development_missing) or "none") + "."
        + (f" Other missing forms: {', '.join(other_missing)}." if other_missing else ""),
        "The frozen T403 label-words baseline uses the print fixture 57f4f3..., "
        "not the corpus edition 35a760...; field metrics are not compared across editions.",
        "Corpus GT 1.1.0 carries no textLines; OCR CER/WER are therefore NOT_RUN "
        "for every corpus form.",
        "The Python metrics engine is a reference reimplementation of "
        "tools/metrics/field_metrics.dart; it is validated against the committed "
        "synthetic fixtures and the published corpus Wohngeld metrics.",
    ]
    b_text_sources = sorted({
        str(form["assignment"].get("textSource"))
        for name in ("B", "AB", "ABC")
        for form in variants.get(name, {}).get("forms", [])
        if form.get("status") == "RUN" and form.get("assignment")
        and form["assignment"].get("textSource")})
    if "pdf-text-layer" in b_text_sources:
        limitations.append(
            "Variant B uses the PDF text layer as its observation source; production "
            "OCR lines are persisted only for the OCR-control page. B therefore "
            "measures assignment quality without OCR noise, and its labels are "
            "computed in the lab rather than on the device.")
    if selection and not selection.get("bDevelopmentFormsChecked"):
        limitations.append(
            "No development form had both a production run and a B assignment "
            "artifact, so D had no development field evidence and retained A even "
            "where B improved on Wohngeld validation. Validation and holdout wins "
            "are report-only.")
    if selection and not selection.get("cDevelopmentFormsChecked"):
        limitations.append(
            "No development form had a C proxy report, so D had no development "
            "proxy evidence.")
    limitations.append(
        "C proxy reports are descriptive per form, including report-only holdout "
        "forms; only development forms can make C eligible for D.")
    limitations.append(
        "C proxy metrics come from the preprocess lab artifact; this benchmark "
        "does not re-run image transforms, so C has no runtime or memory "
        "measurement here. Runtime and memory are reported for field-metric "
        "variants from the immutable run artifacts.")
    if missing_inputs:
        limitations.append(
            "Variant B input: " + (", ".join(missing_inputs.get("B", [])) or "present") + ".")
        limitations.append(
            "Variant C input: " + (", ".join(missing_inputs.get("C", [])) or "present") + ".")
        limitations.append(
            "Composite inputs: AB " + (", ".join(missing_inputs.get("AB", [])) or "present")
            + "; AC " + (", ".join(missing_inputs.get("AC", [])) or "present")
            + "; ABC " + (", ".join(missing_inputs.get("ABC", [])) or "present") + ".")
    return {
        "schemaVersion": 1,
        "kind": "rec-opt-benchmark-report",
        "task": task,
        "tool": {
            "name": "recognition_optimizer.benchmark",
            "version": tool_version or __version__,
            "metricsSemantics": "tools/metrics/field_metrics.dart",
            "matchingIou": 0.5,
        },
        "dataset": {
            "summary": registry.summary(),
            "entries": [entry.public() for entry in registry.entries],
        },
        "baseline": frozen_baseline,
        "reference": reference,
        "variants": variants,
        "selection": selection,
        "comparability": comparability,
        "limitations": limitations,
        "runIndex": outcome["runIndex"],
    }


def _fmt_rate(value: dict[str, Any] | None, digits: int = 4) -> str:
    if not value:
        return "-"
    return f"{value['value']:.{digits}f} ({value['numerator']}/{value['denominator']})"


def _fmt_count(value: dict[str, Any] | None) -> str:
    if not value:
        return "-"
    return f"{value['count']}/{value['denominator']}"


def _fmt_check(value: Any) -> str:
    if isinstance(value, dict):
        if "tp" in value:
            return f"TP {value['tp']} / FP {value['fp']} / FN {value['fn']}"
        if "numerator" in value:
            return f"{value['numerator']}/{value['denominator']}"
        if "count" in value:
            return f"{value['count']}/{value['denominator']}"
    return str(value)


def render_markdown(report: dict[str, Any]) -> str:
    lines: list[str] = []
    add = lines.append
    add("# FEX-DE recognition benchmark (A/B/C/D and isolated combinations)")
    add("")
    add(f"- Task: `{report.get('task', '-')}`")
    add(f"- Tool: `{report['tool']['name']}` v{report['tool']['version']}")
    add(f"- Metrics semantics: `{report['tool']['metricsSemantics']}` (IoU >= 0.5)")
    add("- Deterministic report: no timestamps, no host paths, no live wall clock")
    add("- Scope: Python reference lab; no product Dart/Kotlin changes, no GT or "
        "threshold changes, no second OCR pipeline")
    add("")
    summary = report["dataset"]["summary"]
    add("## Dataset registry")
    add("")
    add(f"{summary['formCount']} forms, {summary['fieldCount']} GT fields. "
        f"Splits: " + ", ".join(f"{name} {count}" for name, count in summary["bySplit"].items()))
    add("")
    add("| Form | Family | Split | Pages | Fields | Source sha | GT sha |")
    add("|---|---|---|---:|---:|---|---|")
    for entry in report["dataset"]["entries"]:
        add(f"| `{entry['formId']}` | {entry['family']} | {entry['split']} | "
            f"{entry['pageCount']} | {entry['fieldCount']} | "
            f"`{entry['sourceSha256'][:12]}` | `{entry['gtSha256'][:12]}` |")
    add("")
    run_index = report.get("runIndex") or {}
    if run_index.get("runs"):
        add("Validated variant-A runs:")
        add("")
        add("| Form | Run | Source sha | Evidence |")
        add("|---|---|---|---|")
        for run_row in run_index["runs"]:
            add(f"| `{run_row['formId']}` | `{run_row['pathLabel']}` | "
                f"`{run_row['sourceSha256'][:12]}` | {run_row.get('evidenceClass') or '-'} |")
        add("")
    if run_index.get("excluded"):
        add("Excluded inputs (recorded, never scored):")
        add("")
        add("| Form | Run | Reason | Detail |")
        add("|---|---|---|---|")
        for run_row in run_index["excluded"]:
            add(f"| `{run_row['formId']}` | `{run_row['pathLabel']}` | "
                f"{run_row['reason']} | {run_row['detail']} |")
        add("")
    baseline = report["baseline"]
    run = baseline["run"]
    add("## Frozen baseline (not comparable to the corpus edition)")
    add("")
    add("| Metric | Value |")
    add("|---|---|")
    add(f"| Run | `{run['id']}` |")
    add(f"| Scorer | `{run['scorer']}` |")
    add(f"| Fixture sha256 | `{run['fixtureSha256']}` |")
    add(f"| Suggestions / labeled | {run['suggestions']} / {run['labeled']} |")
    add(f"| Matched / mismatched | {run['matched']} / {run['mismatched']} |")
    add(f"| Label accuracy | {run['labelAccuracy']:.6f} |")
    add(f"| Label coverage | {run['labelCoverage']:.6f} |")
    add(f"| Checkbox TP/FN/FP | {run['checkbox']['tp']}/{run['checkbox']['fn']}/"
        f"{run['checkbox']['fp']} |")
    add(f"| Type strong / mismatches | {run['types']['strong']} / {run['types']['mismatches']} |")
    add(f"| CER | {run['cer']:.6f} |")
    add("")
    add(baseline.get("editionNote", ""))
    add("")
    add("## Variant status")
    add("")
    add("| Variant | Components | Status | Forms run | Label accuracy | Label F1 | Fully correct |")
    add("|---|---|---|---:|---|---|---|")
    for name in REPORT_VARIANTS:
        block = report["variants"].get(name)
        if block is None:
            add(f"| {name} | - | NOT_REQUESTED | - | - | - | - |")
            continue
        aggregate = block["aggregate"]
        components = "+".join(block.get("composition", {}).get("components", [])) or "-"
        if name in PROXY_ONLY_VARIANTS:
            add(f"| {name} | {components} | {block['status']} | "
                f"{aggregate['formsRun']}/{aggregate['forms']} | "
                f"proxy only | proxy only | proxy only |")
            continue
        labels = aggregate.get("labels", {})
        proxy_note = " (+C proxy)" if aggregate.get("proxy") else ""
        add(f"| {name} | {components} | {block['status']} | "
            f"{aggregate['formsRun']}/{aggregate['forms']} | "
            f"{_fmt_rate(labels.get('accuracy'))}{proxy_note} | "
            f"{labels.get('f1', '-')} | "
            f"{aggregate['counts']['fullyCorrect']['count']}/"
            f"{aggregate['counts']['fullyCorrect']['denominator']} |")
    add("")
    for name in REPORT_VARIANTS:
        block = report["variants"].get(name)
        if block is None:
            continue
        add(f"## Variant {name}")
        add("")
        aggregate = block["aggregate"]
        composition = block.get("composition") or {}
        if composition:
            add(f"- Composition: {'+'.join(composition.get('components', [])) or '-'}; "
                f"field metrics from `{composition.get('fieldMetricsFrom') or 'none'}`; "
                f"proxy from `{composition.get('proxyFrom') or 'none'}`.")
            if composition.get("equivalentTo"):
                add(f"- Field metrics equivalent to variant {composition['equivalentTo']} "
                    "by construction.")
            add("")
        if name in PROXY_ONLY_VARIANTS:
            add("Proxy-only variant: no field metrics are claimed.")
            add("")
            add(f"- Forms {aggregate['formsRun']}/{aggregate['forms']}, pages "
                f"{aggregate['pages']}, improved over identity "
                f"{aggregate['improvedForms']}/{aggregate['formsRun']}")
            if aggregate.get("selectedTransforms"):
                add("- Selected transforms: " + ", ".join(
                    f"{key} ({value})" for key, value in
                    aggregate["selectedTransforms"].items()))
            if aggregate.get("meanLineF1"):
                add("- Mean lineF1: " + ", ".join(
                    f"{key} {value:.6f}" for key, value in
                    aggregate["meanLineF1"].items()))
            add("")
            for form in block["forms"]:
                if form["status"] == "RUN":
                    proxy = form["proxy"]
                    mean = proxy["meanMetrics"]
                    identity = mean.get("identity", {}).get("lineF1")
                    selected_values = [mean[name].get("lineF1", 0.0)
                                       for name in proxy["selectedTransforms"]
                                       if name in mean]
                    best = max(selected_values) if selected_values else 0.0
                    add(f"- `{form['formId']}`: selected "
                        f"{', '.join(proxy['selectedTransforms'])}; lineF1 identity "
                        f"{identity if identity is not None else 0.0:.4f} -> best "
                        f"{best:.4f}; improved over identity: "
                        f"{proxy['improvedOverIdentity']}")
                else:
                    add(f"- `{form['formId']}`: {form['status']} ({form['missingInput']})")
            add("")
            continue
        labels = aggregate["labels"]
        if aggregate["formsRun"] == 0:
            add("No form ran for this variant. Missing inputs: "
                + (", ".join(aggregate["missingInputs"]) or "none") + ".")
            add("")
            add("| Form | Split | Status | Missing input |")
            add("|---|---|---|---|")
            for form in block["forms"]:
                add(f"| `{form['formId']}` | {form['split']} | {form['status']} | "
                    f"`{form['missingInput']}` |")
            add("")
            continue
        add(f"- Predictions / matched / GT fields: {aggregate['detection']['typeAgnostic']['tp']}"
            f" matched; accuracy {_fmt_rate(labels['accuracy'])}")
        add(f"- Label coverage {_fmt_rate(labels['coverage'])}, "
            f"end-to-end recall {_fmt_rate(labels['endToEndRecall'])}, "
            f"precision {_fmt_rate(labels['precision'])}, F1 {labels['f1']}")
        add(f"- Exact match {_fmt_rate(labels['exactMatch'])}, "
            f"normalized match {_fmt_rate(labels['normalizedMatch'])}")
        add(f"- Detection (type-agnostic) P {_fmt_rate(aggregate['detection']['typeAgnostic']['precision'])}, "
            f"R {_fmt_rate(aggregate['detection']['typeAgnostic']['recall'])}; "
            f"same-type P {_fmt_rate(aggregate['detection']['sameType']['precision'])}, "
            f"R {_fmt_rate(aggregate['detection']['sameType']['recall'])}")
        add(f"- Type accuracy {_fmt_rate(aggregate['types']['accuracy'])}; "
            f"fully correct {_fmt_count({'count': aggregate['counts']['fullyCorrect']['count'], 'denominator': aggregate['counts']['fullyCorrect']['denominator']})}")
        if name == "D" and report.get("selection"):
            add(f"- Selected source: "
                f"{', '.join(report['selection']['selected']) or 'A (no development improvement)'}")
        if aggregate.get("proxy"):
            proxy = aggregate["proxy"]
            add(f"- C proxy: {proxy['formsRun']}/{proxy['forms']} forms, pages "
                f"{proxy['pages']}, improved over identity "
                f"{proxy['improvedForms']}/{proxy['formsRun']}; selected "
                + (", ".join(f"{key} ({value})" for key, value in
                             proxy.get("selectedTransforms", {}).items()) or "none"))
        if name in ("B", "AB", "ABC"):
            for form in block["forms"]:
                if form.get("status") == "RUN" and form.get("assignment"):
                    assignment = form["assignment"]
                    add(f"- `{form['formId']}`: engine {assignment.get('engine')}"
                        f"@{assignment.get('engineVersion')}, text source "
                        f"`{assignment.get('textSource')}`, applied "
                        f"{assignment.get('applied')}, unresolved "
                        f"{assignment.get('unresolved')}, ambiguous "
                        f"{assignment.get('ambiguous')}")
        if aggregate["ocr"]["status"] == "RUN":
            add(f"- OCR CER {aggregate['ocr']['cer']['value']:.6f}, "
                f"WER {aggregate['ocr']['wer']['value']:.6f} "
                f"({aggregate['ocr']['forms']} forms)")
        else:
            add("- OCR CER/WER: NOT_RUN (no GT text lines)")
        resources = aggregate["resources"]
        if resources["timingForms"]:
            add(f"- Runtime: analysis {resources['analysisMs'] / 1000:.1f}s, "
                f"production analysis {resources['productionAnalysisMs'] / 1000:.1f}s, "
                f"total {resources['totalMs'] / 1000:.1f}s; "
                f"peak resident {resources['peakResidentBytes']} bytes")
        add("")
        add("| Form | Split | Status | Predictions | Label acc | Coverage | E2E recall | F1 | Fully correct |")
        add("|---|---|---|---:|---|---|---|---|---|")
        for form in block["forms"]:
            if form["status"] != "RUN":
                add(f"| `{form['formId']}` | {form['split']} | {form['status']}: "
                    f"`{form['missingInput']}` | - | - | - | - | - | - |")
                continue
            metrics = form["metrics"]
            form_labels = metrics["labels"]
            add(f"| `{form['formId']}` | {form['split']} | RUN | "
                f"{metrics['predictions']['count']} | "
                f"{_fmt_rate(form_labels['accuracy'])} | "
                f"{_fmt_rate(form_labels['coverage'])} | "
                f"{_fmt_rate(form_labels['endToEndRecall'])} | "
                f"{form_labels['f1']} | "
                f"{metrics['counts']['fullyCorrect']['count']}/"
                f"{metrics['counts']['fullyCorrect']['denominator']} |")
        add("")
    if report.get("reference"):
        reference = report["reference"]
        add("## Official field_metrics reproduction")
        add("")
        add(f"Status: **{reference['status']}** against `{reference['referencePathLabel']}` "
            f"on `{reference.get('formId', '-')}`.")
        add("")
        add("| Check | Official | Lab | Match |")
        add("|---|---|---|---|")
        for check in reference["checks"]:
            response = "yes" if check["match"] else "**no**"
            add(f"| {check['name']} | {_fmt_check(check['expected'])} | "
                f"{_fmt_check(check['actual'])} | {response} |")
        add("")
    if report.get("selection"):
        selection = report["selection"]
        add("## Development-only selection")
        add("")
        add(f"- Policy: {selection['policy']}")
        add(f"- Selection splits: {', '.join(selection.get('selectionSplits', ['development']))}; "
            f"holdout consulted: {selection.get('holdoutConsulted', False)}")
        add(f"- B eligible: {selection['bEligible']} (development forms checked: "
            f"{', '.join(selection.get('bDevelopmentFormsChecked', [])) or 'none'}; "
            f"wins: {', '.join(selection['bDevelopmentWins']) or 'none'})")
        add(f"- C eligible: {selection['cEligible']} (development forms checked: "
            f"{', '.join(selection.get('cDevelopmentFormsChecked', [])) or 'none'}; "
            f"wins: {', '.join(selection['cDevelopmentWins']) or 'none'})")
        add(f"- Selected: {', '.join(selection['selected']) or 'none'}")
        add("")
    add("## Limitations")
    add("")
    for limitation in report.get("limitations", []):
        add(f"- {limitation}")
    add("")
    add("## What can and cannot be compared")
    add("")
    add("| Item | Status | Reason |")
    add("|---|---|---|")
    for item in report["comparability"]:
        add(f"| {item['item']} | {item['status']} | {item['reason']} |")
    add("")
    add("## Reproduce")
    add("")
    add("```sh")
    add("tools/research/recognition_optimizer/.venv/bin/python -m \\")
    add("  recognition_optimizer.benchmark.cli \\")
    add("  --gt-manifest specs/001-scanned-form-workflow/reports/artifacts/"
        "2026-12-04-fex-de-gt/manifest.json \\")
    add("  --run-index <run-index.json> --variant A --variant B --variant C --variant D \\")
    add("  --variant AB --variant AC --variant ABC \\")
    add("  --out-json <report.json> --out-md <report.md>")
    add("```")
    add("")
    return "\n".join(lines)


def write_report(report: dict[str, Any], json_path: str | Path, markdown_path: str | Path) -> None:
    json_text = json.dumps(report, indent=1, sort_keys=True, ensure_ascii=False) + "\n"
    Path(json_path).write_text(json_text, encoding="utf-8")
    Path(markdown_path).write_text(render_markdown(report), encoding="utf-8")
