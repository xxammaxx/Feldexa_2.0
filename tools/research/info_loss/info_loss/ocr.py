"""OCR evidence and raster-page primitives for the lab.

Only the existing offline Tesseract engine is wrapped here, and only as a
diagnostic. It is not added to the product pipeline. The output is a raster
``PagePrimitives`` with OCR lines and word tokens; PDF-only fields stay empty.
"""
from __future__ import annotations

import csv
import io
import subprocess
from dataclasses import dataclass
from pathlib import Path

from .model import PagePrimitives, Rect, TextLine, TextToken


@dataclass(frozen=True)
class OcrEngine:
    name: str
    version: str
    languages: tuple[str, ...]
    oem: int = 1
    psm: int = 3
    dpi: float = 200.0

    def command(self, image: Path, output_base: Path) -> list[str]:
        return [
            "tesseract",
            str(image),
            str(output_base),
            "-l",
            "+".join(self.languages),
            "--oem",
            str(self.oem),
            "--psm",
            str(self.psm),
            "--dpi",
            f"{self.dpi:g}",
            "tsv",
        ]


def tesseract_version() -> OcrEngine:
    completed = subprocess.run(["tesseract", "--version"], capture_output=True, text=True)
    line = (completed.stdout or completed.stderr).splitlines()[0]
    version = line.split()[1] if len(line.split()) > 1 else "unknown"
    return OcrEngine(name="tesseract", version=version, languages=("eng",))


def parse_tesseract_tsv(text: str, page_index: int, width_pt: float, height_pt: float, dpi: float) -> PagePrimitives:
    """Parse Tesseract TSV word rows into one raster page.

    Tesseract reports pixel boxes; they are converted to page points with the
    same ``72/dpi`` factor the renderer used. Rows with non-positive confidence
    or blank text are not evidence and are dropped.
    """
    scale = 72.0 / dpi
    rows = list(csv.DictReader(io.StringIO(text), delimiter="\t"))
    tokens: list[TextToken] = []
    by_line: dict[int, list[tuple[dict[str, str], Rect]]] = {}
    for row in rows:
        if row.get("level") != "5":
            continue
        word = row.get("text", "")
        try:
            confidence = float(row.get("conf", "-1"))
        except ValueError:
            continue
        if not word.strip() or confidence < 0:
            continue
        left = int(row["left"]) * scale
        top = int(row["top"]) * scale
        rect = Rect(
            left,
            top,
            (int(row["left"]) + int(row["width"])) * scale - left,
            (int(row["top"]) + int(row["height"])) * scale - top,
        )
        line_number = int(row["line_num"])
        tokens.append(
            TextToken(
                text=word,
                rect=rect,
                source="ocr",
                confidence=confidence / 100.0,
                line_index=line_number,
                order=len(tokens),
            )
        )
        by_line.setdefault(line_number, []).append((row, rect))
    lines: list[TextLine] = []
    for line_number in sorted(by_line):
        entries = sorted(by_line[line_number], key=lambda item: int(item[0]["word_num"]))
        rect = entries[0][1]
        for _, other in entries[1:]:
            rect = rect.union(other)
        confidences = [float(row["conf"]) / 100.0 for row, _ in entries]
        lines.append(
            TextLine(
                text=" ".join(row["text"] for row, _ in entries),
                rect=rect,
                source="ocr",
                reading_order=line_number,
                confidence=sum(confidences) / len(confidences),
            )
        )
    return PagePrimitives(
        page_index=page_index,
        width_pt=width_pt,
        height_pt=height_pt,
        rotation=0,
        source_kind="raster",
        text_lines=tuple(lines),
        tokens=tuple(tokens),
        raster_width_px=round(width_pt * dpi / 72.0),
        raster_height_px=round(height_pt * dpi / 72.0),
        dpi=dpi,
    )


def run_ocr(image: Path, output_base: Path, engine: OcrEngine) -> str:
    completed = subprocess.run(engine.command(image, output_base), capture_output=True, text=True)
    if completed.returncode != 0:
        raise RuntimeError(f"tesseract failed: {completed.stderr[:300]}")
    return output_base.with_suffix(".tsv").read_text(encoding="utf-8")
