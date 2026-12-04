"""Command line entry point: run a transform pipeline on one page.

Example::

    .venv/bin/python -m recognition_optimizer.preprocess.cli \
        --pdf host-local/Wohngeldantrag.pdf --page 0 --dpi 200 \
        --transform flatten --transform clahe \
        --output-dir <run>/reports/recognition-optimizer/cli/wohngeld-p0

The command writes ``metrics.json`` and sample PNGs (original, transformed,
gray, field masks, text masks, GT overlay). It never calls the product
pipeline and never claims OCR results.
"""
from __future__ import annotations

import argparse
import json
import platform
import resource
import sys
import time
from pathlib import Path

import cv2
import numpy as np

from .dataset import load_context, save_png
from .evaluate import evaluate_image
from .masks import build_field_mask, build_text_mask
from .transforms import (
    PageScale,
    TransformStep,
    apply_pipeline,
    luminance601,
    parse_step,
)

__all__ = ["main", "run"]


def _overlay(image: np.ndarray, context) -> np.ndarray:
    canvas = cv2.cvtColor(image, cv2.COLOR_RGB2BGR)
    for box in context.text_boxes:
        cv2.rectangle(
            canvas,
            (int(round(box.x0)), int(round(box.y0))),
            (int(round(box.x1)), int(round(box.y1))),
            (60, 200, 60),
            1,
        )
    for box in context.field_boxes:
        cv2.rectangle(
            canvas,
            (int(round(box.x0)), int(round(box.y0))),
            (int(round(box.x1)), int(round(box.y1))),
            (220, 120, 40),
            1,
        )
    for box in context.checkbox_boxes:
        cv2.rectangle(
            canvas,
            (int(round(box.x0)), int(round(box.y0))),
            (int(round(box.x1)), int(round(box.y1))),
            (40, 40, 220),
            1,
        )
    return cv2.cvtColor(canvas, cv2.COLOR_BGR2RGB)


def run(
    pdf: Path,
    page: int,
    dpi: float,
    steps: list[TransformStep],
    output_dir: Path,
    *,
    gt_path: Path | None = None,
    with_text: bool = True,
    with_geometry: bool = True,
    tag: str | None = None,
    repeat: int = 1,
) -> dict:
    render, context = load_context(
        pdf, page, dpi, gt_path=gt_path, with_text=with_text
    )
    scale = render.scale
    timings: list[float] = []
    pipeline = None
    for _ in range(max(1, repeat)):
        started = time.perf_counter()
        pipeline = apply_pipeline(render.rgb, steps, scale)
        timings.append((time.perf_counter() - started) * 1000.0)
    assert pipeline is not None
    candidate = pipeline.image
    metrics = evaluate_image(candidate, context, geometry=with_geometry)

    candidate_rgb = (
        np.repeat(candidate[:, :, None], 3, axis=2)
        if candidate.ndim == 2
        else candidate[:, :, :3]
    )
    candidate_field = build_field_mask(
        candidate_rgb, render.width_pt, render.height_pt, context.mask_config
    )
    candidate_text = build_text_mask(
        candidate_rgb,
        candidate_field.mask,
        candidate_field.stats,
        context.text_config,
    )
    candidate_gray = luminance601(candidate_rgb)

    output_dir.mkdir(parents=True, exist_ok=True)
    prefix = tag or f"{pdf.stem}-p{page + 1}-{int(round(dpi))}dpi"
    save_png(output_dir / f"{prefix}-original.png", render.rgb)
    save_png(output_dir / f"{prefix}-transformed.png", candidate_rgb)
    save_png(output_dir / f"{prefix}-gray.png", candidate_gray)
    save_png(
        output_dir / f"{prefix}-field-mask-original.png",
        context.field_mask.mask.astype(np.uint8) * 255,
    )
    save_png(
        output_dir / f"{prefix}-field-mask-transformed.png",
        candidate_field.mask.astype(np.uint8) * 255,
    )
    save_png(
        output_dir / f"{prefix}-text-mask-original.png",
        context.text_mask.gray,
    )
    save_png(
        output_dir / f"{prefix}-text-mask-transformed.png",
        candidate_text.gray,
    )
    save_png(output_dir / f"{prefix}-overlay.png", _overlay(render.rgb, context))
    if pipeline.steps and pipeline.steps[-1].name in ("binarize", "identity"):
        if pipeline.steps[-1].name == "binarize":
            save_png(output_dir / f"{prefix}-binary.png", candidate_rgb)

    result = {
        "schemaVersion": 1,
        "task": "REC-OPT-PREPROCESS",
        "mode": "cli",
        "pdf": str(pdf),
        "pageIndex": page,
        "pageNumber": page + 1,
        "dpi": dpi,
        "pageSizePt": [render.width_pt, render.height_pt],
        "rasterPx": [int(render.rgb.shape[1]), int(render.rgb.shape[0])],
        "transforms": [
            {"name": step.name, "params": dict(step.params), "info": step.info}
            for step in pipeline.steps
        ],
        "runtimeMs": {
            "median": round(float(np.median(timings)), 3),
            "min": round(float(np.min(timings)), 3),
            "runs": len(timings),
            "pixels": int(render.rgb.shape[0] * render.rgb.shape[1]),
            "nsPerPixel": round(
                float(np.median(timings))
                * 1_000_000.0
                / max(1, render.rgb.shape[0] * render.rgb.shape[1]),
                3,
            ),
        },
        "peakRssMb": round(
            resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024.0, 3
        ),
        "environment": {
            "python": platform.python_version(),
            "opencv": cv2.__version__,
            "numpy": np.__version__,
        },
        "evidence": {
            "textBoxes": len(context.text_boxes),
            "fieldBoxes": len(context.field_boxes),
            "checkboxBoxes": len(context.checkbox_boxes),
            "blankBoxes": len(context.blank_boxes),
            "groundTruth": str(gt_path) if gt_path else None,
        },
        "reference": {
            "fieldMaskPixels": context.field_mask.mask_pixels,
            "fieldMaskEvidence": context.field_mask.evidence,
            "fieldMaskReason": context.field_mask.reason,
            "backgroundSource": context.field_mask.stats.source,
            "textMaskContrast": [
                context.text_mask.contrast_low,
                context.text_mask.contrast_high,
            ],
            "textMaskInvertedPixels": context.text_mask.inverted_pixels,
            "textMaskDarkTiles": context.text_mask.dark_tile_count,
        },
        "candidate": {
            "fieldMaskPixels": candidate_field.mask_pixels,
            "fieldMaskEvidence": candidate_field.evidence,
            "fieldMaskReason": candidate_field.reason,
            "backgroundSource": candidate_field.stats.source,
            "textMaskContrast": [
                candidate_text.contrast_low,
                candidate_text.contrast_high,
            ],
            "textMaskInvertedPixels": candidate_text.inverted_pixels,
            "textMaskDarkTiles": candidate_text.dark_tile_count,
        },
        "metrics": metrics,
        "artifacts": {
            "original": f"{prefix}-original.png",
            "transformed": f"{prefix}-transformed.png",
            "gray": f"{prefix}-gray.png",
            "fieldMaskOriginal": f"{prefix}-field-mask-original.png",
            "fieldMaskTransformed": f"{prefix}-field-mask-transformed.png",
            "textMaskOriginal": f"{prefix}-text-mask-original.png",
            "textMaskTransformed": f"{prefix}-text-mask-transformed.png",
            "overlay": f"{prefix}-overlay.png",
            **(
                {"binary": f"{prefix}-binary.png"}
                if pipeline.steps and pipeline.steps[-1].name == "binarize"
                else {}
            ),
        },
    }
    metrics_path = output_dir / "metrics.json"
    metrics_path.write_text(
        json.dumps(result, indent=1, sort_keys=True) + "\n", encoding="utf-8"
    )
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run one pre-processing pipeline on one PDF page."
    )
    parser.add_argument("--pdf", required=True, type=Path)
    parser.add_argument("--page", default=0, type=int, help="zero-based page index")
    parser.add_argument("--dpi", default=200.0, type=float)
    parser.add_argument(
        "--transform",
        action="append",
        default=None,
        metavar="NAME[:key=value,...]",
        help="repeatable; applied in order (default: identity)",
    )
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--gt", default=None, type=Path)
    parser.add_argument("--tag", default=None)
    parser.add_argument("--repeat", default=1, type=int)
    parser.add_argument("--no-text", action="store_true")
    parser.add_argument("--no-geometry", action="store_true")
    args = parser.parse_args(argv)
    steps = (
        [parse_step(text) for text in args.transform]
        if args.transform
        else [TransformStep("identity")]
    )
    result = run(
        args.pdf,
        args.page,
        args.dpi,
        steps,
        args.output_dir,
        gt_path=args.gt,
        with_text=not args.no_text,
        with_geometry=not args.no_geometry,
        tag=args.tag,
        repeat=args.repeat,
    )
    metrics = result["metrics"]
    print(
        f"{result['pdf']} page {result['pageNumber']} dpi {result['dpi']} "
        f"transforms={','.join(step['name'] for step in result['transforms'])} "
        f"ssim={metrics['ssim_to_reference']:.4f} "
        f"fieldMaskIoU={metrics['field_mask']['iou']:.3f} "
        f"textMaskSSIM={metrics['text_mask']['ssim']:.3f} "
        f"lineShare={metrics['lines']['line_ink_share']:.3f} "
        f"time={result['runtimeMs']['median']:.1f}ms"
    )
    print(str(args.output_dir / "metrics.json"))
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
