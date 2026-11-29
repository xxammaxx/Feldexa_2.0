#!/usr/bin/env bash
# T389F A/B measurement: render both fixtures once, then run the host harness.
#
# One Poppler 200 DPI binary-PPM rendering per page is the single source for
# both paths (the harness derives the production gray raster from exactly the
# same pixels). The measurement tool is `tools/evaluation/t389_ab_measurement.dart`
# and its output is content-free.
#
# Usage (repository root):
#   tools/evaluation/t389_ab_measurement.sh <out.json> [repeat]
#
# Evidence class: NONE (host). No device, no OCR model, no second rendering.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: tools/evaluation/t389_ab_measurement.sh <out.json> [repeat]" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$1"
REPEAT="${2:-5}"
DART="${DART:-$HOME/flutter/bin/dart}"
PDFTOPPM="${PDFTOPPM:-pdftoppm}"
DPI=200
FIXTURES=(sf-001 sf-006)

command -v "$PDFTOPPM" >/dev/null ||
  { echo "pdftoppm is not available" >&2; exit 2; }
[[ -x "$DART" ]] || { echo "dart is not available at $DART" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/t389f-ab-render.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

ARGS=(
  --catalog apps/feldexa_app/assets/fixtures/catalog.json
  --repeat "$REPEAT"
  --out "$OUT"
)

for fixture in "${FIXTURES[@]}"; do
  pdf="apps/feldexa_app/assets/fixtures/${fixture}.pdf"
  [[ -f "$pdf" ]] || { echo "missing fixture $pdf" >&2; exit 2; }
  echo "render: $PDFTOPPM -r $DPI $pdf $WORK/$fixture" >&2
  "$PDFTOPPM" -r "$DPI" "$pdf" "$WORK/$fixture"
  ARGS+=(--ocr "${fixture}=apps/feldexa_app/assets/fixtures/${fixture}.expected-ocr.json")
  while IFS= read -r page; do
    ARGS+=(--page "${fixture}=${page}")
  done < <(find "$WORK" -maxdepth 1 -name "${fixture}-*.ppm" | sort -V)
done

echo "tool: ${PDFTOPPM} $( "$PDFTOPPM" -v 2>&1 | head -1 )" >&2
cd "$ROOT"
"$DART" run tools/evaluation/t389_ab_measurement.dart "${ARGS[@]}"
