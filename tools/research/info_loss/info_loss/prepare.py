"""Prepare deterministic raster, mask, line-clean and OCR artifacts.

This CLI is the auditable preparation step for the information-loss lab. It
invokes host tools only (pdftoppm, the Dart mask bridge, Tesseract) and writes
one directory per DPI::

    <artifacts>/pdf/                 PDF evidence shared by all DPI
    <artifacts>/<dpi>/render/        pdftoppm PNG and RGBA dumps
    <artifacts>/<dpi>/mask-p<N>.pgm  production text mask
    <artifacts>/<dpi>/fieldmask-p<N>.pgm
    <artifacts>/<dpi>/fields-p<N>.json
    <artifacts>/<dpi>/lineclean-p<N>.png
    <artifacts>/<dpi>/ocr-p<N>-<variant>.tsv

The mask bridge is the existing production detector/mask code; no OCR or
reference text is an input to rendering or masking.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Sequence

import numpy as np
from PIL import Image

from .lineclean import remove_ruling_lines

REPO_ROOT = Path(__file__).resolve().parents[4]
BRIDGE = Path(__file__).resolve().parent.parent / "bridge" / "mask_bridge.dart"
VARIANTS = ("orig", "mask", "clean")


def _dpi_dir(artifacts: Path, dpi: float) -> Path:
    return artifacts / f"{dpi:g}"


def _page_size_pt(pdf: Path, artifacts: Path) -> tuple[float, float]:
    info = artifacts / "pdf" / "pdfinfo.txt"
    text = info.read_text(encoding="utf-8") if info.exists() else subprocess.run(
        ["pdfinfo", str(pdf)], capture_output=True, text=True, check=True
    ).stdout
    match = re.search(r"Page size:\s*([\d.]+) x ([\d.]+) pts", text)
    if not match:
        raise RuntimeError("pdfinfo has no Page size")
    return float(match.group(1)), float(match.group(2))


def render(pdf: Path, artifacts: Path, dpi: float) -> None:
    out = _dpi_dir(artifacts, dpi) / "render"
    out.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        ["pdftoppm", "-r", f"{dpi:g}", "-png", str(pdf), str(out / "page")],
        check=True,
    )


def rgba(artifacts: Path, dpi: float) -> None:
    render_dir = _dpi_dir(artifacts, dpi) / "render"
    for image in sorted(render_dir.glob("page-*.png")):
        target = image.with_suffix(".rgba")
        if target.exists() and target.stat().st_mtime >= image.stat().st_mtime:
            continue
        array = np.array(Image.open(image).convert("RGBA"), dtype=np.uint8)
        array.tofile(target)


def masks(pdf: Path, artifacts: Path, dpi: float, *, dart: str) -> None:
    width_pt, height_pt = _page_size_pt(pdf, artifacts)
    root = _dpi_dir(artifacts, dpi)
    render_dir = root / "render"
    for image in sorted(render_dir.glob("page-*.png")):
        index = int(image.stem.split("-")[-1])
        rgba_path = image.with_suffix(".rgba")
        width, height = Image.open(image).size
        command = [
            dart,
            "run",
            str(BRIDGE),
            str(rgba_path),
            str(width),
            str(height),
            f"{width_pt:g}",
            f"{height_pt:g}",
            str(index - 1),
            str(root / f"mask-p{index}.pgm"),
            str(root / f"fieldmask-p{index}.pgm"),
            str(root / f"fields-p{index}.json"),
        ]
        subprocess.run(command, cwd=REPO_ROOT, check=True)


def lineclean(artifacts: Path, dpi: float) -> None:
    root = _dpi_dir(artifacts, dpi)
    for image in sorted((root / "render").glob("page-*.png")):
        index = int(image.stem.split("-")[-1])
        gray = np.array(Image.open(image).convert("L"), dtype=np.uint8)
        result = remove_ruling_lines(gray, dpi=dpi)
        Image.fromarray(result.gray).save(root / f"lineclean-p{index}.png")
        (root / f"lineclean-p{index}.json").write_text(
            json.dumps(result.stats, indent=1) + "\n", encoding="utf-8"
        )


def ocr(artifacts: Path, dpi: float, *, workers: int = 4) -> None:
    root = _dpi_dir(artifacts, dpi)
    jobs: list[list[str]] = []
    for index in sorted(
        int(path.stem.split("-")[-1]) for path in (root / "render").glob("page-*.png")
    ):
        images = {
            "orig": root / "render" / f"page-{index}.png",
            "mask": root / f"mask-p{index}.pgm",
            "clean": root / f"lineclean-p{index}.png",
        }
        for variant, image in images.items():
            jobs.append([
                "tesseract", str(image), str(root / f"ocr-p{index}-{variant}"),
                "-l", "eng", "--oem", "1", "--psm", "3",
                "--dpi", f"{dpi:g}", "tsv",
            ])
    # Tesseract links OpenMP. Under system load its default team spins at
    # barriers and starves itself; one thread per process is both faster and
    # deterministic. Concurrency is provided by separate processes instead.
    environment = {**os.environ, "OMP_THREAD_LIMIT": "1"}
    with ThreadPoolExecutor(max_workers=workers) as pool:
        for command in jobs:
            pool.submit(
                subprocess.run, command, check=True, capture_output=True, env=environment
            )
    print(f"ocr: {len(jobs)} runs at {dpi:g} dpi")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", required=True, type=Path)
    parser.add_argument("--artifacts", required=True, type=Path)
    parser.add_argument("--dpi", action="append", type=float, required=True)
    parser.add_argument("--stage", choices=("all", "render", "rgba", "mask", "clean", "ocr"), default="all")
    parser.add_argument("--dart", default=str(Path.home() / "flutter/bin/cache/dart-sdk/bin/dart"))
    parser.add_argument("--workers", type=int, default=4)
    args = parser.parse_args(argv)
    (args.artifacts / "pdf").mkdir(parents=True, exist_ok=True)
    for dpi in args.dpi:
        if args.stage in ("all", "render"):
            render(args.pdf, args.artifacts, dpi)
        if args.stage in ("all", "rgba"):
            rgba(args.artifacts, dpi)
        if args.stage in ("all", "mask"):
            masks(args.pdf, args.artifacts, dpi, dart=args.dart)
        if args.stage in ("all", "clean"):
            lineclean(args.artifacts, dpi)
        if args.stage in ("all", "ocr"):
            ocr(args.artifacts, dpi, workers=args.workers)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
