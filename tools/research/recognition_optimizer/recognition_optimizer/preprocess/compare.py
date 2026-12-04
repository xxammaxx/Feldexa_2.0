"""Deterministic, measured pre-processing comparison for the recognition lab.

The command renders host-local PDF pages at several resolutions, applies a
fixed set of transform variants and measures what each variant preserves or
improves. It is a *proxy*: no Android OCR is run, no product prediction is
used, and no transform is claimed to improve recognition on a device.

Example::

    .venv/bin/python -m recognition_optimizer.preprocess.compare \
        --config /tmp/preprocess-cases.json \
        --dpi 150 --dpi 200 --dpi 300 \
        --output-json reports/recognition-optimizer/FEX-DE-PREPROCESS-CONT.json \
        --output-markdown reports/recognition-optimizer/FEX-DE-PREPROCESS-CONT.md

The case file is deterministic JSON::

    {
      "cases": [
        {"id": "t403", "pdf": "/host/path/Wohngeldantrag.pdf",
         "pages": [0, 1, 4], "gt": "/host/path/checkbox-gt.json"},
        {"id": "bafoeg-formblatt-1", "pdf": "/host/path/bafoeg-formblatt-1.pdf",
         "pages": [0, 4], "gt": "/host/path/development/bafoeg-formblatt-1.json"}
      ]
    }

Definitions used by the report (all PROXY):

* ``lineF1`` - harmonic mean of the geometric edge recall and precision of the
  Python field-frame proxy (``evaluate.geometric_proxy``). It measures printed
  box/line evidence, not OCR line detection.
* ``boxIoU`` - IoU of the Python field-mask mirror against the input's own
  mirror. It measures field-area preservation, not product detection.
* Text-mask preservation - ``text_dark_recall``, ``text_dark_lost_fraction``,
  ``text_ink_retention``, polarity and ``false_inversion`` from the text-mask
  mirror.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.metadata
import json
import platform
import resource
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

import cv2
import numpy as np

from .dataset import load_context
from .evaluate import evaluate_image
from .transforms import TransformStep, apply_pipeline

__all__ = [
    "CaseSpec",
    "VARIANTS",
    "load_cases",
    "variant_steps",
    "harmonic_mean",
    "run_comparison",
    "write_markdown",
    "main",
]

VARIANTS: dict[str, tuple[str, ...]] = {
    "identity": (),
    "flatten": ("flatten",),
    "shadow": ("shadow",),
    "deskew": ("deskew",),
    "clahe": ("clahe",),
    "contrast": ("contrast",),
    "denoise": ("denoise",),
    "binarize": ("binarize",),
    "flatten+shadow": ("flatten", "shadow"),
    "flatten+clahe": ("flatten", "clahe"),
    "shadow+clahe": ("shadow", "clahe"),
    "flatten+shadow+clahe": ("flatten", "shadow", "clahe"),
    "flatten+deskew+clahe": ("flatten", "deskew", "clahe"),
}

_TEXT_LOST_LIMIT = 0.02
_TEXT_RETENTION_FLOOR = 0.95
_LINE_GAIN_MIN = 0.005
_BOX_GAIN_MIN = 0.005


@dataclass(frozen=True)
class CaseSpec:
    id: str
    pdf: Path
    pages: tuple[int, ...]
    gt: Path | None = None


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_cases(path: str | Path) -> list[CaseSpec]:
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    raw_cases = data.get("cases")
    if not isinstance(raw_cases, list) or not raw_cases:
        raise ValueError("case file must contain a non-empty 'cases' list")
    cases: list[CaseSpec] = []
    seen: set[str] = set()
    for raw in raw_cases:
        if not isinstance(raw, Mapping):
            raise ValueError("every case must be an object")
        case_id = str(raw.get("id", "")).strip()
        if not case_id or case_id in seen:
            raise ValueError(f"case id must be non-empty and unique: {case_id!r}")
        seen.add(case_id)
        pdf = Path(str(raw.get("pdf", "")))
        if not pdf.is_file():
            raise FileNotFoundError(pdf)
        pages_raw = raw.get("pages", [])
        if not isinstance(pages_raw, list) or not pages_raw:
            raise ValueError(f"case {case_id!r} needs a non-empty 'pages' list")
        pages = tuple(int(value) for value in pages_raw)
        if len(set(pages)) != len(pages) or any(page < 0 for page in pages):
            raise ValueError(f"case {case_id!r} pages must be unique and >= 0")
        gt_raw = raw.get("gt")
        gt = Path(str(gt_raw)) if gt_raw else None
        if gt is not None and not gt.is_file():
            raise FileNotFoundError(gt)
        cases.append(CaseSpec(case_id, pdf, pages, gt))
    return cases


def variant_steps(name: str) -> tuple[TransformStep, ...]:
    try:
        names = VARIANTS[name]
    except KeyError:
        known = ", ".join(VARIANTS)
        raise ValueError(f"unknown variant {name!r}; known: {known}") from None
    return tuple(TransformStep(step_name) for step_name in names)


def harmonic_mean(left: float | None, right: float | None) -> float | None:
    if left is None or right is None:
        return None
    total = float(left) + float(right)
    return 0.0 if total == 0.0 else 2.0 * float(left) * float(right) / total


def _peak_rss_mb() -> float:
    value = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return round(value / 1024.0, 3)


def _median(values: Iterable[float | None]) -> float | None:
    usable = [float(value) for value in values if value is not None]
    if not usable:
        return None
    return round(float(np.median(usable)), 6)


def _environment() -> dict[str, str]:
    def version(name: str) -> str:
        try:
            return importlib.metadata.version(name)
        except importlib.metadata.PackageNotFoundError:
            return "unknown"

    return {
        "python": platform.python_version(),
        "numpy": np.__version__,
        "opencv": cv2.__version__,
        "scipy": version("scipy"),
        "scikit-image": version("scikit-image"),
        "platform": platform.system(),
    }


def _row_metrics(
    metrics: dict[str, Any], runtime_ms: list[float]
) -> dict[str, Any]:
    geometry = metrics.get("geometry") or {}
    edge_recall = geometry.get("edge_recall")
    edge_precision = geometry.get("edge_precision")
    text = metrics.get("text", {})
    text_mask = metrics.get("text_mask", {})
    field_mask = metrics.get("field_mask", {})
    return {
        "lineF1": harmonic_mean(edge_recall, edge_precision),
        "edgeRecall": edge_recall,
        "edgePrecision": edge_precision,
        "boxIoU": field_mask.get("iou"),
        "boxRecall": field_mask.get("recall"),
        "boxPrecision": field_mask.get("precision"),
        "ssim": metrics.get("ssim_to_reference"),
        "lowFrequencyRange": metrics.get("low_frequency_range"),
        "lineInkShare": (metrics.get("lines") or {}).get("line_ink_share"),
        "textInkRetention": text.get("text_ink_retention"),
        "textLostBoxFraction": text.get("text_lost_box_fraction"),
        "textMaskSSIM": text_mask.get("ssim"),
        "textDarkRecall": text_mask.get("text_dark_recall"),
        "textDarkLostFraction": text_mask.get("text_dark_lost_fraction"),
        "textMaskPolarity": text_mask.get("candidate_polarity"),
        "falseInversion": bool(text_mask.get("false_inversion")),
        "runtimeMsMedian": round(float(np.median(runtime_ms)), 3),
        "runtimeMsRuns": len(runtime_ms),
        "peakRssMb": _peak_rss_mb(),
    }


def run_comparison(
    cases: Sequence[CaseSpec],
    dpis: Sequence[float],
    *,
    variant_names: Sequence[str] | None = None,
    repeat: int = 3,
    threads: int = 0,
) -> dict[str, Any]:
    if repeat < 1:
        raise ValueError("repeat must be at least 1")
    if threads < 0:
        raise ValueError("threads must be >= 0")
    cv2.setNumThreads(int(threads))
    selected_variants = list(variant_names or VARIANTS)
    for name in selected_variants:
        variant_steps(name)
    results: list[dict[str, Any]] = []
    inputs: list[dict[str, Any]] = []
    for case in cases:
        inputs.append(
            {
                "id": case.id,
                "pdf": str(case.pdf),
                "pdfSha256": _sha256(case.pdf),
                "pages": list(case.pages),
                "gt": str(case.gt) if case.gt else None,
                "gtSha256": _sha256(case.gt) if case.gt else None,
            }
        )
        for page_index in case.pages:
            for dpi in dpis:
                render, context = load_context(
                    case.pdf,
                    page_index,
                    float(dpi),
                    gt_path=case.gt,
                    with_text=True,
                )
                rows: list[dict[str, Any]] = []
                for name in selected_variants:
                    steps = variant_steps(name)
                    timings: list[float] = []
                    pipeline = None
                    for _ in range(repeat):
                        started = time.perf_counter()
                        pipeline = apply_pipeline(render.rgb, steps, render.scale)
                        timings.append((time.perf_counter() - started) * 1000.0)
                    assert pipeline is not None
                    metrics = evaluate_image(pipeline.image, context)
                    rows.append(
                        {
                            "variant": name,
                            "steps": [
                                {"name": step.name, "params": dict(step.params)}
                                for step in steps
                            ],
                            "transformInfo": [
                                {"name": applied.name, "info": applied.info}
                                for applied in pipeline.steps
                            ],
                            "metrics": _row_metrics(metrics, timings),
                        }
                    )
                    print(
                        f"{case.id} p{page_index + 1} {int(round(dpi))}dpi "
                        f"{name}: lineF1={rows[-1]['metrics']['lineF1']} "
                        f"boxIoU={rows[-1]['metrics']['boxIoU']} "
                        f"lost={rows[-1]['metrics']['textLostBoxFraction']} "
                        f"ssim={rows[-1]['metrics']['ssim']}",
                        flush=True,
                    )
                results.append(
                    {
                        "case": case.id,
                        "pageIndex": page_index,
                        "pageNumber": page_index + 1,
                        "dpi": float(dpi),
                        "rasterPx": [int(render.rgb.shape[1]), int(render.rgb.shape[0])],
                        "pageSizePt": [render.width_pt, render.height_pt],
                        "reference": {
                            "textBoxes": len(context.text_boxes),
                            "fieldBoxes": len(context.field_boxes),
                            "checkboxBoxes": len(context.checkbox_boxes),
                            "blankBoxes": len(context.blank_boxes),
                            "fieldMaskPixels": context.field_mask.mask_pixels,
                        },
                        "rows": rows,
                    }
                )
    summary = _summarise(results, selected_variants)
    return {
        "schemaVersion": 1,
        "kind": "fex-de-preprocess-comparison",
        "task": "REC-OPT-PREPROCESS-CONT",
        "evidenceClass": "PROXY",
        "note": (
            "Clean PDF renders and Python proxies only. No Android OCR, no product "
            "prediction, no ground-truth or threshold change."
        ),
        "config": {
            "dpis": [float(dpi) for dpi in dpis],
            "repeat": int(repeat),
            "threads": int(threads),
            "variants": selected_variants,
            "thresholds": {
                "textLostBoxFractionMax": _TEXT_LOST_LIMIT,
                "textRetentionMin": _TEXT_RETENTION_FLOOR,
                "lineGainMin": _LINE_GAIN_MIN,
                "boxGainMin": _BOX_GAIN_MIN,
            },
        },
        "environment": _environment(),
        "inputs": inputs,
        "results": results,
        "summary": summary,
    }


def _summarise(
    results: Sequence[dict[str, Any]], variant_names: Sequence[str]
) -> dict[str, Any]:
    identity_by_run: dict[tuple[str, int, float], dict[str, Any]] = {}
    for result in results:
        for row in result["rows"]:
            if row["variant"] == "identity":
                key = (result["case"], result["pageIndex"], result["dpi"])
                identity_by_run[key] = row["metrics"]
    variants: list[dict[str, Any]] = []
    for name in variant_names:
        rows: list[tuple[dict[str, Any], dict[str, Any]]] = []
        for result in results:
            key = (result["case"], result["pageIndex"], result["dpi"])
            for row in result["rows"]:
                if row["variant"] == name:
                    rows.append((result, row["metrics"]))
        if not rows:
            continue
        line_deltas: list[float] = []
        box_deltas: list[float] = []
        for result, metrics in rows:
            key = (result["case"], result["pageIndex"], result["dpi"])
            baseline = identity_by_run.get(key)
            if baseline is None:
                continue
            if metrics["lineF1"] is not None and baseline["lineF1"] is not None:
                line_deltas.append(metrics["lineF1"] - baseline["lineF1"])
            if metrics["boxIoU"] is not None and baseline["boxIoU"] is not None:
                box_deltas.append(metrics["boxIoU"] - baseline["boxIoU"])
        inversion_count = sum(1 for _, metrics in rows if metrics["falseInversion"])
        max_lost = max(
            (metrics["textLostBoxFraction"] or 0.0 for _, metrics in rows),
            default=0.0,
        )
        retention = _median(metrics["textInkRetention"] for _, metrics in rows)
        non_destructive = (
            inversion_count == 0
            and max_lost <= _TEXT_LOST_LIMIT
            and (retention is None or retention >= _TEXT_RETENTION_FLOOR)
        )
        median_line_delta = _median(line_deltas)
        median_box_delta = _median(box_deltas)
        gain = non_destructive and (
            (median_line_delta is not None and median_line_delta >= _LINE_GAIN_MIN)
            or (median_box_delta is not None and median_box_delta >= _BOX_GAIN_MIN)
        )
        variants.append(
            {
                "variant": name,
                "runs": len(rows),
                "medianLineF1": _median(metrics["lineF1"] for _, metrics in rows),
                "medianBoxIoU": _median(metrics["boxIoU"] for _, metrics in rows),
                "medianSsim": _median(metrics["ssim"] for _, metrics in rows),
                "medianLowFrequencyRange": _median(
                    metrics["lowFrequencyRange"] for _, metrics in rows
                ),
                "medianTextInkRetention": retention,
                "maxTextLostBoxFraction": round(max_lost, 6),
                "medianTextMaskSsim": _median(
                    metrics["textMaskSSIM"] for _, metrics in rows
                ),
                "falseInversionCount": inversion_count,
                "medianRuntimeMs": _median(
                    metrics["runtimeMsMedian"] for _, metrics in rows
                ),
                "peakRssMb": max(metrics["peakRssMb"] for _, metrics in rows),
                "medianLineF1Delta": median_line_delta,
                "medianBoxIoUDelta": median_box_delta,
                "nonDestructive": bool(non_destructive),
                "recommended": bool(gain),
            }
        )
    recommended = [entry["variant"] for entry in variants if entry["recommended"]]
    return {
        "variants": variants,
        "recommended": recommended,
        "identityBaseline": next(
            (entry for entry in variants if entry["variant"] == "identity"), None
        ),
    }


def _fmt(value: Any, digits: int = 4) -> str:
    if value is None:
        return "-"
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, float):
        return f"{value:.{digits}f}"
    return str(value)


def write_markdown(report: Mapping[str, Any]) -> str:
    lines: list[str] = []
    lines.append("# FEX-DE-PREPROCESS-CONT — measured pre-processing comparison\n")
    lines.append("**Evidence class: PROXY.** Clean host-local PDF renders and Python")
    lines.append("mirrors only. No Android OCR, no product prediction, no ground-truth")
    lines.append("or threshold change. Runtimes and memory are host measurements.\n")
    lines.append("## Inputs\n")
    lines.append("| Case | Pages | PDF sha256 | GT | GT sha256 |")
    lines.append("|---|---|---|---|---|")
    for item in report["inputs"]:
        lines.append(
            "| {id} | {pages} | `{pdfsha}` | {gt} | `{gtsha}` |".format(
                id=item["id"],
                pages=", ".join(str(page + 1) for page in item["pages"]),
                pdfsha=item["pdfSha256"],
                gt=item["gt"] or "-",
                gtsha=item["gtSha256"] or "-",
            )
        )
    lines.append("\n## Summary (all pages and DPIs)\n")
    lines.append(
        "| Variant | Runs | lineF1 | ΔlineF1 | boxIoU | ΔboxIoU | SSIM | "
        "TextRetention | MaxLost | Inversions | Runtime ms | Peak RSS MB | Non-destructive | Recommended |"
    )
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---|")
    for entry in report["summary"]["variants"]:
        lines.append(
            "| {variant} | {runs} | {line} | {dline} | {box} | {dbox} | {ssim} | "
            "{ret} | {lost} | {inv} | {runtime} | {rss} | {nd} | {rec} |".format(
                variant=entry["variant"],
                runs=entry["runs"],
                line=_fmt(entry["medianLineF1"]),
                dline=_fmt(entry["medianLineF1Delta"]),
                box=_fmt(entry["medianBoxIoU"]),
                dbox=_fmt(entry["medianBoxIoUDelta"]),
                ssim=_fmt(entry["medianSsim"]),
                ret=_fmt(entry["medianTextInkRetention"]),
                lost=_fmt(entry["maxTextLostBoxFraction"]),
                inv=entry["falseInversionCount"],
                runtime=_fmt(entry["medianRuntimeMs"], 1),
                rss=_fmt(entry["peakRssMb"], 1),
                nd=_fmt(entry["nonDestructive"]),
                rec=_fmt(entry["recommended"]),
            )
        )
    lines.append("")
    lines.append(
        "`lineF1` is the harmonic mean of the geometric edge recall/precision "
        "of the printed-frame proxy; `boxIoU` is the field-mask mirror IoU "
        "against the input's own mirror. Neither is an OCR result. Peak RSS is "
        "the process high-water mark and is monotonic across rows; identity "
        "performs no transform work."
    )
    lines.append("\n## Per-page results\n")
    for result in report["results"]:
        lines.append(
            f"### {result['case']} page {result['pageNumber']} at "
            f"{int(round(result['dpi']))} dpi\n"
        )
        lines.append(
            "| Variant | lineF1 | boxIoU | SSIM | TextRetention | LostBoxes | "
            "TextMaskSSIM | Inversion | Runtime ms |"
        )
        lines.append("|---|---:|---:|---:|---:|---:|---:|---|---:|")
        for row in result["rows"]:
            metrics = row["metrics"]
            lines.append(
                "| {variant} | {line} | {box} | {ssim} | {ret} | {lost} | "
                "{tmssim} | {inv} | {runtime} |".format(
                    variant=row["variant"],
                    line=_fmt(metrics["lineF1"]),
                    box=_fmt(metrics["boxIoU"]),
                    ssim=_fmt(metrics["ssim"]),
                    ret=_fmt(metrics["textInkRetention"]),
                    lost=_fmt(metrics["textLostBoxFraction"]),
                    tmssim=_fmt(metrics["textMaskSSIM"]),
                    inv=_fmt(metrics["falseInversion"]),
                    runtime=_fmt(metrics["runtimeMsMedian"], 1),
                )
            )
        lines.append("")
    lines.append("## Recommendation\n")
    recommended = report["summary"]["recommended"]
    if recommended:
        lines.append(
            "Measured, non-destructive gain (thresholds in the JSON): "
            + ", ".join(f"`{name}`" for name in recommended)
            + "."
        )
    else:
        lines.append(
            "No transform shows a measured, non-destructive gain on these clean "
            "renders. Keep the identity path; do not add pre-processing for clean "
            "PDF imports."
        )
    lines.append("")
    lines.append("## Environment\n")
    for key, value in report["environment"].items():
        lines.append(f"- {key}: {value}")
    lines.append("")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Deterministic measured comparison of pre-processing variants."
    )
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--dpi", action="append", type=float, default=None)
    parser.add_argument("--variant", action="append", default=None)
    parser.add_argument("--repeat", default=3, type=int)
    parser.add_argument(
        "--threads",
        default=0,
        type=int,
        help="OpenCV worker threads; 0 keeps the library default, 1 bounds CPU",
    )
    parser.add_argument("--output-json", required=True, type=Path)
    parser.add_argument("--output-markdown", default=None, type=Path)
    args = parser.parse_args(argv)
    cases = load_cases(args.config)
    dpis = args.dpi or [150.0, 200.0, 300.0]
    report = run_comparison(
        cases,
        dpis,
        variant_names=args.variant,
        repeat=args.repeat,
        threads=args.threads,
    )
    args.output_json.parent.mkdir(parents=True, exist_ok=True)
    args.output_json.write_text(
        json.dumps(report, indent=1, sort_keys=True) + "\n", encoding="utf-8"
    )
    if args.output_markdown:
        args.output_markdown.parent.mkdir(parents=True, exist_ok=True)
        args.output_markdown.write_text(write_markdown(report), encoding="utf-8")
    print(str(args.output_json))
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
