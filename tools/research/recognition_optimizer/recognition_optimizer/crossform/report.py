"""Deterministic Markdown renderers for cross-form evidence."""
from __future__ import annotations

from typing import Any, Mapping, Sequence

from .evaluate import METRICS, PRIMARY_METRIC, metric_value


def _pct(value: Mapping[str, Any]) -> str:
    numerator = int(value["numerator"])
    denominator = int(value["denominator"])
    if denominator == 0:
        return "0/0"
    return f"{numerator}/{denominator} = {numerator / denominator:.4f}"


def _rate(value: Mapping[str, Any]) -> str:
    numerator = int(value["numerator"])
    denominator = int(value["denominator"])
    return f"{numerator / denominator:.4f}" if denominator else "-"


def _family_row(name: str, block: Mapping[str, Any]) -> str:
    detection = block["detection"]
    return "| {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} |".format(
        name,
        block.get("forms", "-"),
        block["gtFields"],
        block["predictions"],
        block["matched"],
        _rate(detection["typeAgnostic"]["precision"]),
        _rate(detection["typeAgnostic"]["recall"]),
        _rate(detection["typeAgnostic"]["f1"]),
        _rate(detection["sameType"]["precision"]),
        _rate(detection["sameType"]["recall"]),
        _rate(detection["sameType"]["f1"]),
        _rate(block["labels"]["accuracy"]),
        _rate(block["labels"]["coverage"]),
        _rate(block["labels"]["endToEndRecall"]),
    )


def _family_row2(name: str, block: Mapping[str, Any]) -> str:
    return "| {} | {} | {} | {} | {} |".format(
        name,
        block["gtFields"],
        _rate(block["types"]["accuracy"]),
        _pct(block["fullyCorrect"]["rate"]),
        _rate(block["detection"]["typeAgnostic"]["recall"]),
    )


def render_evaluation_md(evaluation: Mapping[str, Any], *, title: str) -> str:
    dataset = evaluation.get("dataset") or {}
    lines: list[str] = [f"# {title}", ""]
    lines += [
        "| Property | Value |",
        "|---|---|",
        f"| GT artifact | `{dataset.get('artifact')}` |",
        f"| GT manifest SHA-256 | `{dataset.get('manifestSha256')}` |",
        f"| Extractor | {dataset.get('extractorVersion') or '-'} |",
        f"| GT forms / fields | {dataset.get('gtForms')} / {dataset.get('fieldCount')} |",
        f"| Fingerprint | `{dataset.get('fingerprint')}` |",
        f"| Predictions fingerprint | `{dataset.get('predictionsFingerprint')}` |",
        "",
        "Metric semantics: `tools/metrics/field_metrics.dart` (IoU >= 0.5, official "
        "label normalizer). Fractions are exact; displayed rates use four decimals.",
        "",
        "## Families",
        "",
        "| Family | Forms | Fields | Pred. | Matched | P | R | F1 | Same P | Same R | Same F1 | Label acc. | Label cov. | E2E recall |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    forms = evaluation.get("forms") or {}
    families = evaluation.get("families") or {}
    for family in sorted(families):
        block = dict(families[family])
        block["forms"] = sum(1 for form in forms.values()
                             if form.get("family") == family)
        lines.append(_family_row(family, block))
    lines.append(_family_row("**All**", dict(evaluation.get("all") or {},
                                             forms=len(forms))))
    lines += [
        "",
        "## Type accuracy and fully-correct fields",
        "",
        "| Family | Fields | Type acc. | Fully correct | Detection recall |",
        "|---|---:|---:|---|---:|",
    ]
    for family in sorted(families):
        lines.append(_family_row2(family, families[family]))
    lines.append(_family_row2("**All**", evaluation.get("all") or {}))
    lines += ["", "## Macro averages", "",
              "| Metric | Over forms | Over families |",
              "|---|---:|---:|"]
    macro = evaluation.get("macro") or {}
    over_forms = macro.get("overForms") or {}
    over_families = macro.get("overFamilies") or {}
    for name in METRICS:
        value_forms = over_forms.get(name) or {}
        value_families = over_families.get(name) or {}
        lines.append("| {} | {} | {} |".format(
            name,
            f"{value_forms['mean']:.4f} ({value_forms['samples']})"
            if value_forms.get("mean") is not None else "-",
            f"{value_families['mean']:.4f} ({value_families['samples']})"
            if value_families.get("mean") is not None else "-",
        ))
    worst = evaluation.get("worst") or {}
    lines += ["", "## Worst cases", "",
              "Primary ranking metric: `fullyCorrectRate` (matched + same type + "
              "normalized-correct label, divided by all GT fields).", "",
              "| Scope | Id | Value |", "|---|---|---:|"]
    for scope in ("family", "form"):
        item = worst.get(scope) or {}
        lines.append(f"| {scope} | `{item.get('id')}` | {item.get('value')} |")
    lines += ["", "| Metric | Worst family | Worst form |", "|---|---|---|"]
    by_family = worst.get("byFamilyMetric") or {}
    by_form = worst.get("byFormMetric") or {}
    for name in METRICS:
        family = by_family.get(name) or {}
        form = by_form.get(name) or {}
        lines.append("| {} | `{}` ({}) | `{}` ({}) |".format(
            name, family.get("id"), family.get("value"),
            form.get("id"), form.get("value")))
    lines += ["", "## Field, label and type gaps", "",
              "The two labeled-gap columns are disjoint and sum to the "
              "label-accuracy gap (matched GT fields with labels minus correct "
              "normalized claims). The label-required column uses the coverage "
              "denominator and is reported separately.", "",
              "| Family | Unmatched GT | False predictions | Labeled no claim | "
              "Wrong normalized claim | Labeled gap total | "
              "Label-required no claim | Wrong type |",
              "|---|---:|---:|---:|---:|---:|---:|---:|"]
    for family in sorted(families):
        block = families[family]
        gaps = block["gaps"]
        lines.append("| {} | {} | {} | {} | {} | {} | {} | {} |".format(
            family,
            gaps["field"]["unmatchedGt"],
            gaps["field"]["falsePredictions"],
            gaps["label"]["matchedLabeledWithoutClaim"],
            gaps["label"]["matchedWrongNormalizedClaim"],
            gaps["label"]["matchedLabeledGapTotal"],
            gaps["label"]["matchedLabelRequiredWithoutClaim"],
            gaps["type"]["wrongType"],
        ))
    gaps = (evaluation.get("all") or {})["gaps"]
    lines.append("| **All** | {} | {} | {} | {} | {} | {} | {} |".format(
        gaps["field"]["unmatchedGt"], gaps["field"]["falsePredictions"],
        gaps["label"]["matchedLabeledWithoutClaim"],
        gaps["label"]["matchedWrongNormalizedClaim"],
        gaps["label"]["matchedLabeledGapTotal"],
        gaps["label"]["matchedLabelRequiredWithoutClaim"],
        gaps["type"]["wrongType"]))
    lines += ["", "## Per form", "",
              "| Form | Family | Split | Fields | Pred. | Matched | P | R | "
              "Label acc. | Label cov. | E2E | Type acc. | Fully correct |",
              "|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
    for form_id in sorted(forms):
        block = forms[form_id]
        lines.append("| {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} | {} |".format(
            form_id, block.get("family"), block.get("split"), block["gtFields"],
            block["predictions"], block["matched"],
            _rate(block["detection"]["typeAgnostic"]["precision"]),
            _rate(block["detection"]["typeAgnostic"]["recall"]),
            _rate(block["labels"]["accuracy"]),
            _rate(block["labels"]["coverage"]),
            _rate(block["labels"]["endToEndRecall"]),
            _rate(block["types"]["accuracy"]),
            _pct(block["fullyCorrect"]["rate"]),
        ))
    lines += ["", "## Prediction sources", "",
              "| Source | Forms | Head | Evidence class |",
              "|---|---:|---|---|"]
    for source in dataset.get("sources") or []:
        lines.append("| {} | {} | `{}` | {} |".format(
            source.get("label"), source.get("forms"), source.get("head"),
            source.get("evidenceClass")))
    lines.append("")
    return "\n".join(lines)


def render_comparison_md(comparison: Mapping[str, Any], *, title: str) -> str:
    summary = comparison.get("summary") or {}
    lines: list[str] = [f"# {title}", ""]
    lines += [
        f"| Status | `{comparison.get('status')}` |",
        "|---|---|",
        f"| Baseline forms | {summary.get('baselineForms')} |",
        f"| Candidate forms | {summary.get('candidateForms')} |",
        f"| Missing / extra | {summary.get('missingForms')} / {summary.get('extraForms')} |",
        f"| Regressed forms | {summary.get('regressedForms')} |",
        f"| Improved forms | {summary.get('improvedForms')} |",
        f"| Regressions / improvements | {summary.get('regressions')} / {summary.get('improvements')} |",
        f"| Tolerance | {comparison.get('tolerance')} |",
        f"| Tracked metrics | {', '.join(comparison.get('trackedMetrics') or [])} |",
        "",
        "## Regressions",
        "",
        "| Form | Metric | Baseline | Candidate | Delta |",
        "|---|---|---|---:|---:|",
    ]
    for item in comparison.get("regressions") or []:
        baseline = item.get("baseline") or {}
        candidate = item.get("candidate") or {}
        lines.append("| {} | {} | {} | {} | {} |".format(
            item.get("formId") or "-", item.get("metric"),
            f"{baseline.get('numerator')}/{baseline.get('denominator')}"
            if baseline else "-",
            f"{candidate.get('numerator')}/{candidate.get('denominator')}"
            if candidate else "-",
            item.get("rateDelta")))
    lines += ["", "## Improvements", "",
              "| Form | Metric | Baseline | Candidate | Delta |",
              "|---|---|---|---:|---:|"]
    for item in comparison.get("improvements") or []:
        baseline = item.get("baseline") or {}
        candidate = item.get("candidate") or {}
        lines.append("| {} | {} | {} | {} | {} |".format(
            item.get("formId") or "-", item.get("metric"),
            f"{baseline.get('numerator')}/{baseline.get('denominator')}"
            if baseline else "-",
            f"{candidate.get('numerator')}/{candidate.get('denominator')}"
            if candidate else "-",
            item.get("rateDelta")))
    dataset = comparison.get("dataset") or {}
    lines += ["", "## Dataset integrity", "",
              f"- Baseline fingerprint: `{dataset.get('baselineFingerprint')}`",
              f"- Candidate fingerprint: `{dataset.get('candidateFingerprint')}`",
              f"- Manifest changed: {dataset.get('manifestChanged')}",
              f"- GT hash mismatches: {len(dataset.get('gtHashMismatches') or [])}",
              f"- Dataset change allowed: {dataset.get('allowed')}",
              "", "## Per-form status", "",
              "| Form | Status | Regressed metrics | Improved metrics |",
              "|---|---|---|---|"]
    for form_id in sorted(comparison.get("forms") or {}):
        row = comparison["forms"][form_id]
        lines.append("| {} | {} | {} | {} |".format(
            form_id, row.get("status"),
            ", ".join(row.get("regressedMetrics") or []) or "-",
            ", ".join(row.get("improvedMetrics") or []) or "-"))
    lines.append("")
    return "\n".join(lines)


def render_validation_md(validation: Mapping[str, Any], *, title: str) -> str:
    checked = validation.get("checked") or {}
    lines: list[str] = [f"# {title}", ""]
    lines += [
        f"| Status | `{validation.get('status')}` |",
        "|---|---|",
        f"| Checked per-form files | {checked.get('referenceMetricsFiles')} |",
        f"| Checked summary forms / families | {checked.get('summaryForms')} / {checked.get('summaryFamilies')} |",
        f"| Checked integer values | {checked.get('values')} |",
        f"| Mismatches | {len(validation.get('mismatches') or [])} |",
        "",
        "## Mismatches",
        "",
        "| Form | Path | Evaluation | Reference |",
        "|---|---|---:|---:|",
    ]
    for item in validation.get("mismatches") or []:
        lines.append("| {} | {} | {} | {} |".format(
            item.get("formId"), item.get("path"), item.get("evaluation"),
            item.get("reference")))
    lines += ["", "## Presentation-only differences", "",
              "| Kind | Count | Note |", "|---|---:|---|"]
    for name, block in sorted((validation.get("presentationDifferences") or {}).items()):
        lines.append("| {} | {} | {} |".format(
            name, block.get("count"), block.get("note")))
    lines.append("")
    return "\n".join(lines)
