#!/usr/bin/env bash
# FEX-DE-CROSSFORM-HARNESS host driver: generic corpus recognition baseline.
#
# Runs integration_test/android_corpus_recognition_test.dart once for the forms
# selected from the frozen FEX-DE corpus manifest. The driver:
#
#   * selects forms by split/family/id and verifies every host-local PDF's
#     SHA-256, byte size and page count before anything reaches the device;
#   * binds `emulator-5554` / API 35 / AVD `T025_Pixel7_API35_KVM_20261115`
#     exactly like the T403 Wohngeld driver;
#   * stages the PDFs and the staged manifest, verifies every staged copy's
#     size and SHA-256 on the device, and refuses a missing or extra file;
#   * runs one serialized integration test (no parallel form tests) and pulls
#     each per-form prediction file through `run-as` while the app is installed;
#   * validates the pulled records and writes `predictions.json` (the
#     FEX-DE-METRICS seam) plus a non-scoring `summary.json`;
#   * records an evidence directory with the input manifest, hashes, exact
#     commands, exit codes and per-form outputs.
#
# Recognized document text never reaches host logs; it stays in the app-private
# prediction files and in the evidence directory, which is not a log.
#
# Usage (repo root):
#   tools/android/fex_corpus_drive.sh --split validation
#   tools/android/fex_corpus_drive.sh --form wohngeld-bayern-mietzuschuss \
#       --form justiz-beratungshilfe
#   tools/android/fex_corpus_drive.sh --split all --plan
#
# Options:
#   --split development|validation|holdout|all   repeatable; default all
#   --form ID                                    repeatable
#   --family FAMILY                              repeatable
#   --manifest PATH                              corpus manifest
#   --corpus-root PATH                           host-local corpus root
#   --device-dir PATH                            device staging directory
#   --run-dir PATH                               scratch directory
#   --evidence-dir PATH                          evidence directory
#   --plan                                       host-only selection/hash check
#
# The corpus PDFs stay host-local; this script never modifies one.
set -uo pipefail

SERIAL="${FEX_CORPUS_SERIAL:-emulator-5554}"
EXPECTED_AVD="${FEX_CORPUS_AVD:-T025_Pixel7_API35_KVM_20261115}"
EXPECTED_API="${FEX_CORPUS_API:-35}"
ADB="${FEX_CORPUS_ADB:-$HOME/Android/Sdk/platform-tools/adb}"
FLUTTER="${FEX_CORPUS_FLUTTER:-$HOME/flutter/bin/flutter}"
COMPUTE_SLOT="${FEX_CORPUS_COMPUTE_SLOT:-$HOME/.agents/skills/pi-maintainer/scripts/compute_slot.py}"
# AGP/JDK image transforms fail with a JDK newer than the Android Studio
# runtime; prefer the studio JBR when the caller did not pin JAVA_HOME.
if [[ -z "${JAVA_HOME:-}" && -x "$HOME/.feldexa-toolchain/studio/android-studio/jbr/bin/java" ]]; then
  export JAVA_HOME="$HOME/.feldexa-toolchain/studio/android-studio/jbr"
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/apps/feldexa_app"
TEST_FILE="integration_test/android_corpus_recognition_test.dart"
MANIFEST="${FEX_CORPUS_MANIFEST:-$ROOT/tools/corpus/fex-de/manifest.json}"
CORPUS_ROOT="${FEX_DE_CORPUS_DIR:-$ROOT/../../corpus/fex-de}"
STAGING="${FEX_CORPUS_DEVICE_DIR:-/data/local/tmp/fex-corpus-fixtures}"
APP_ID="de.feldexa.app"
SELECTOR="$ROOT/tools/corpus/fex-de/select_corpus.py"
PREDICTIONS_TOOL="$ROOT/tools/corpus/fex-de/corpus_predictions.py"
LOCK_FILE="$ROOT/../../reports/fex-de/corpus/.drive.lock"
DEFAULT_EVIDENCE_BASE="$ROOT/../../reports/fex-de/corpus"

ORIGINAL_ARGS=("$@")
SPLITS=()
FORMS=()
FAMILIES=()
PLAN=0
RUN_DIR_OPT=""
EVIDENCE_DIR_OPT=""

usage() {
  sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

fail() {
  log "FEX-CORPUS DRIVER: $*"
  exit 1
}

log() { printf '%s\n' "$*"; }

record() {
  printf '%s\n' "$*" >>"$COMMANDS"
  log "$*"
}

record_exit() {
  local code="$1"
  shift
  record "exit=$code cmd=$*"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --split)
      [[ $# -ge 2 ]] || fail "missing value for --split"
      SPLITS+=("$2")
      shift 2
      ;;
    --form)
      [[ $# -ge 2 ]] || fail "missing value for --form"
      FORMS+=("$2")
      shift 2
      ;;
    --family)
      [[ $# -ge 2 ]] || fail "missing value for --family"
      FAMILIES+=("$2")
      shift 2
      ;;
    --manifest)
      [[ $# -ge 2 ]] || fail "missing value for --manifest"
      MANIFEST="$2"
      shift 2
      ;;
    --corpus-root)
      [[ $# -ge 2 ]] || fail "missing value for --corpus-root"
      CORPUS_ROOT="$2"
      shift 2
      ;;
    --device-dir)
      [[ $# -ge 2 ]] || fail "missing value for --device-dir"
      STAGING="$2"
      shift 2
      ;;
    --run-dir)
      [[ $# -ge 2 ]] || fail "missing value for --run-dir"
      RUN_DIR_OPT="$2"
      shift 2
      ;;
    --evidence-dir)
      [[ $# -ge 2 ]] || fail "missing value for --evidence-dir"
      EVIDENCE_DIR_OPT="$2"
      shift 2
      ;;
    --plan)
      PLAN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      fail "unknown argument: $1"
      ;;
  esac
done

for split in "${SPLITS[@]}"; do
  case "$split" in
    development|validation|holdout|all) ;;
    *) fail "unknown split: $split" ;;
  esac
done
[[ "$STAGING" =~ ^/[A-Za-z0-9._/-]+$ ]] \
  || fail "unsafe device staging directory: $STAGING"

SELECT_ARGS=(--manifest "$MANIFEST" --corpus-root "$CORPUS_ROOT" --device-dir "$STAGING")
SPLIT_ALL=0
for split in "${SPLITS[@]}"; do
  [[ "$split" == "all" ]] && SPLIT_ALL=1
done
if [[ "$SPLIT_ALL" -eq 0 ]]; then
  for split in "${SPLITS[@]}"; do
    SELECT_ARGS+=(--split "$split")
  done
fi
for family in "${FAMILIES[@]}"; do
  SELECT_ARGS+=(--family "$family")
done
for form in "${FORMS[@]}"; do
  SELECT_ARGS+=(--form "$form")
done

# ---------------------------------------------------------------------------
# Plan mode: host-only selection and hash verification, no emulator, no permit.
# ---------------------------------------------------------------------------
if [[ "$PLAN" -eq 1 ]]; then
  PLAN_RUN_DIR="${RUN_DIR_OPT:-$(mktemp -d "${TMPDIR:-/tmp}/feldexa-fex-corpus-plan.XXXXXX")}"
  mkdir -p "$PLAN_RUN_DIR"
  STAGED="$PLAN_RUN_DIR/staged-manifest.json"
  python3 "$SELECTOR" "${SELECT_ARGS[@]}" --output "$STAGED"
  PLAN_EXIT=$?
  if [[ "$PLAN_EXIT" -ne 0 ]]; then
    log "FEX-CORPUS DRIVER: plan verification failed (exit $PLAN_EXIT)"
    exit "$PLAN_EXIT"
  fi
  log "FEX-CORPUS DRIVER: PLAN PASS staged=$STAGED"
  exit 0
fi

# ---------------------------------------------------------------------------
# Serialize runs before claiming the heavy permit.
#
# The admitted child inherits the still-open lock descriptor through the permit
# parent, so it must not try to lock the same file again.
# ---------------------------------------------------------------------------
if [[ "${FEX_CORPUS_PERMIT_ADMITTED:-0}" != "1" ]]; then
  command -v flock >/dev/null 2>&1 || fail "flock is required to serialize corpus runs"
  mkdir -p "$(dirname "$LOCK_FILE")"
  exec 9>"$LOCK_FILE"
  if ! flock --nonblock 9; then
    fail "another corpus drive run holds $LOCK_FILE"
  fi

  # Start the shared ADB server before the permit so the daemon cannot inherit
  # the permit lock descriptors.
  "$ADB" start-server >/dev/null 2>&1 || true

  [[ -f "$COMPUTE_SLOT" ]] || fail "compute_slot.py not found at $COMPUTE_SLOT"
  export FEX_CORPUS_PERMIT_ADMITTED=1
  exec python3 "$COMPUTE_SLOT" --wait --resource build --resource emulator -- \
    "$ROOT/tools/android/fex_corpus_drive.sh" "${ORIGINAL_ARGS[@]}"
fi

RUN_DIR="${RUN_DIR_OPT:-$(mktemp -d "${TMPDIR:-/tmp}/feldexa-fex-corpus-run.XXXXXX")}"
EVIDENCE_DIR="${EVIDENCE_DIR_OPT:-${FEX_CORPUS_EVIDENCE_DIR:-$DEFAULT_EVIDENCE_BASE/run-$(date -u +%Y%m%dT%H%M%SZ)}}"
FORM_DIR="$EVIDENCE_DIR/forms"
STAGED="$EVIDENCE_DIR/staged-manifest.json"
LOG="$EVIDENCE_DIR/integration.log"
COMMANDS="$EVIDENCE_DIR/commands.log"
DEVICE_JSON="$EVIDENCE_DIR/device.json"
INPUTS_JSON="$EVIDENCE_DIR/inputs.json"
EVIDENCE_JSON="$EVIDENCE_DIR/evidence.json"
PREDICTIONS_JSON="$EVIDENCE_DIR/predictions.json"
SUMMARY_JSON="$EVIDENCE_DIR/summary.json"
TEST_EXIT_FILE="$RUN_DIR/test-exit.txt"
PUB_LOG="$RUN_DIR/pub-get.log"

mkdir -p "$RUN_DIR" "$EVIDENCE_DIR" "$FORM_DIR"
: >"$COMMANDS"

TEST_PID=""
ACK_PID=""
DEVICE_BOUND=0
CLEANED=0

cleanup() {
  [[ "$CLEANED" -eq 1 ]] && return
  CLEANED=1
  if [[ -n "$ACK_PID" ]] && kill -0 "$ACK_PID" 2>/dev/null; then
    kill -TERM "$ACK_PID" 2>/dev/null || true
    wait "$ACK_PID" 2>/dev/null || true
  fi
  if [[ -n "$TEST_PID" ]] && kill -0 "$TEST_PID" 2>/dev/null; then
    kill -TERM "$TEST_PID" 2>/dev/null || true
    wait "$TEST_PID" 2>/dev/null || true
  fi
  if [[ "$DEVICE_BOUND" -eq 1 ]]; then
    "$ADB" -s "$SERIAL" shell rm -rf "$STAGING" 2>/dev/null || true
    "$ADB" -s "$SERIAL" shell pm clear "$APP_ID" 2>/dev/null || true
    "$ADB" -s "$SERIAL" shell am force-stop "$APP_ID" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

adb_shell() {
  [[ "$DEVICE_BOUND" -eq 1 ]] || return 1
  "$ADB" -s "$SERIAL" shell "$@" 2>/dev/null | tr -d '\r'
}

# ---------------------------------------------------------------------------
# 1. Host selection and verification (fail closed before any device work).
# ---------------------------------------------------------------------------
python3 "$SELECTOR" "${SELECT_ARGS[@]}" --output "$STAGED"
SELECT_EXIT=$?
record_exit "$SELECT_EXIT" "python3 $SELECTOR ${SELECT_ARGS[*]} --output $STAGED"
[[ "$SELECT_EXIT" -eq 0 ]] || fail "host corpus selection/verification failed (exit $SELECT_EXIT)"

mapfile -t FORM_ROWS < <(python3 - "$STAGED" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    staged = json.load(handle)
for form in staged["forms"]:
    print(
        "\t".join(
            [
                form["id"],
                form["family"],
                form["split"],
                form["localPath"],
                form["sha256"],
                str(form["sizeBytes"]),
                str(form["pageCount"]),
            ]
        )
    )
PY
)
[[ "${#FORM_ROWS[@]}" -gt 0 ]] || fail "staged manifest carries no forms"
FORM_IDS=()
FORM_FAMILIES=()
FORM_SPLITS=()
FORM_LOCALS=()
FORM_SHAS=()
FORM_SIZES=()
FORM_PAGES=()
for row in "${FORM_ROWS[@]}"; do
  IFS=$'\t' read -r form_id form_family form_split form_local form_sha form_size form_pages <<<"$row"
  [[ -n "$form_id" ]] || fail "staged manifest row is malformed"
  FORM_IDS+=("$form_id")
  FORM_FAMILIES+=("$form_family")
  FORM_SPLITS+=("$form_split")
  FORM_LOCALS+=("$form_local")
  FORM_SHAS+=("$form_sha")
  FORM_SIZES+=("$form_size")
  FORM_PAGES+=("$form_pages")
done
record "SELECTED:FORMS=${#FORM_IDS[@]}:CORPUS_ROOT=$CORPUS_ROOT"
record "STAGED_MANIFEST:sha256=$(sha256sum "$STAGED" | awk '{print $1}')"

# ---------------------------------------------------------------------------
# 2. Device binding.
# ---------------------------------------------------------------------------
mapfile -t TRANSPORTS < <("$ADB" devices | awk 'NR>1 && NF>=2 {print $1" "$2}')
EMULATORS=()
for entry in "${TRANSPORTS[@]}"; do
  serial="${entry%% *}"
  state="${entry##* }"
  [[ "$serial" =~ ^emulator-[0-9]+$ ]] && EMULATORS+=("$serial $state")
done
[[ "${#EMULATORS[@]}" -eq 1 ]] || fail "expected exactly one attached emulator transport, found ${#EMULATORS[@]}"
[[ "${EMULATORS[0]}" == "$SERIAL device" ]] || fail "attached emulator is '${EMULATORS[0]}', expected '$SERIAL device'"
DEVICE_BOUND=1

API="$(adb_shell getprop ro.build.version.sdk)"
AVD_NAME="$(adb_shell getprop ro.boot.qemu.avd_name)"
BOOT="$(adb_shell getprop sys.boot_completed)"
QEMU="$(adb_shell getprop ro.kernel.qemu)"
[[ "$API" == "$EXPECTED_API" ]] || fail "API $API != $EXPECTED_API"
[[ "$AVD_NAME" == "$EXPECTED_AVD" ]] || fail "AVD '$AVD_NAME' != '$EXPECTED_AVD'"
[[ "$BOOT" == "1" ]] || fail "emulator is not booted (sys.boot_completed='$BOOT')"
[[ "$QEMU" == "1" ]] || fail "device is not an emulator (ro.kernel.qemu='$QEMU')"
record "DEVICE_BOUND:serial=$SERIAL:api=$API:avd=$AVD_NAME"
adb_shell input keyevent KEYCODE_WAKEUP >/dev/null || true
adb_shell wm dismiss-keyguard >/dev/null || true

python3 - "$DEVICE_JSON" "$SERIAL" "$AVD_NAME" "$API" "$BOOT" "$QEMU" <<'PY'
import json
import sys

path, serial, avd, api, boot, qemu = sys.argv[1:7]
with open(path, "w", encoding="utf-8") as handle:
    json.dump(
        {
            "serial": serial,
            "avd": avd,
            "api": int(api),
            "bootCompleted": boot == "1",
            "qemu": qemu == "1",
        },
        handle,
        indent=1,
    )
    handle.write("\n")
PY

# ---------------------------------------------------------------------------
# 3. Stage the selected PDFs and the staged manifest; verify both sides.
# ---------------------------------------------------------------------------
"$ADB" -s "$SERIAL" shell rm -rf "$STAGING" >/dev/null 2>&1 || true
adb_shell mkdir -p "$STAGING" || fail "cannot create $STAGING"
adb_shell chmod 777 "$STAGING" || fail "cannot open $STAGING"

for index in "${!FORM_IDS[@]}"; do
  form_id="${FORM_IDS[$index]}"
  host_file="$CORPUS_ROOT/${FORM_LOCALS[$index]}"
  [[ -f "$host_file" ]] || fail "missing host file for $form_id: $host_file"
  "$ADB" -s "$SERIAL" push "$host_file" "$STAGING/$form_id.pdf" >/dev/null 2>&1 \
    || fail "cannot push $form_id.pdf"
  adb_shell chmod 666 "$STAGING/$form_id.pdf" || fail "cannot chmod $form_id.pdf"
  device_size="$(adb_shell stat -c %s "$STAGING/$form_id.pdf")"
  device_sha="$(adb_shell sha256sum "$STAGING/$form_id.pdf" | awk '{print $1}')"
  [[ "$device_size" == "${FORM_SIZES[$index]}" ]] \
    || fail "staged size for $form_id is $device_size, expected ${FORM_SIZES[$index]}"
  [[ "$device_sha" == "${FORM_SHAS[$index]}" ]] \
    || fail "staged sha256 for $form_id is $device_sha, expected ${FORM_SHAS[$index]}"
  record "STAGED_VERIFIED:$form_id:bytes=$device_size:sha256=$device_sha:pages=${FORM_PAGES[$index]}"
done

mapfile -t STAGED_PDFS < <(adb_shell ls "$STAGING" | grep -E '^[a-z0-9-]+\.pdf$' | sort)
EXPECTED_PDFS=()
for form_id in "${FORM_IDS[@]}"; do
  EXPECTED_PDFS+=("$form_id.pdf")
done
mapfile -t EXPECTED_PDFS < <(printf '%s\n' "${EXPECTED_PDFS[@]}" | sort)
if [[ "${STAGED_PDFS[*]-}" != "${EXPECTED_PDFS[*]-}" ]]; then
  MISSING_PDFS=()
  EXTRA_PDFS=()
  for expected in "${EXPECTED_PDFS[@]}"; do
    printf '%s\n' "${STAGED_PDFS[@]-}" | grep -Fxq "$expected" || MISSING_PDFS+=("$expected")
  done
  for staged in "${STAGED_PDFS[@]-}"; do
    printf '%s\n' "${EXPECTED_PDFS[@]}" | grep -Fxq "$staged" || EXTRA_PDFS+=("$staged")
  done
  fail "staging set mismatch: missing=[${MISSING_PDFS[*]-}] extra=[${EXTRA_PDFS[*]-}]"
fi

HOST_MANIFEST_SHA="$(sha256sum "$STAGED" | awk '{print $1}')"
"$ADB" -s "$SERIAL" push "$STAGED" "$STAGING/manifest.json" >/dev/null 2>&1 \
  || fail "cannot stage the manifest"
adb_shell chmod 666 "$STAGING/manifest.json" || fail "cannot chmod the staged manifest"
DEVICE_MANIFEST_SHA="$(adb_shell sha256sum "$STAGING/manifest.json" | awk '{print $1}')"
[[ "$DEVICE_MANIFEST_SHA" == "$HOST_MANIFEST_SHA" ]] \
  || fail "staged manifest sha256 $DEVICE_MANIFEST_SHA != host $HOST_MANIFEST_SHA"
record "MANIFEST_STAGED:sha256=$DEVICE_MANIFEST_SHA"

# ---------------------------------------------------------------------------
# 4. Run the serialized integration test and pull records while installed.
# ---------------------------------------------------------------------------
cd "$ROOT"
"$FLUTTER" pub get --offline --directory "$APP" >"$PUB_LOG" 2>&1
PUB_EXIT=$?
record_exit "$PUB_EXIT" "flutter pub get --offline --directory $APP"
[[ "$PUB_EXIT" -eq 0 ]] || fail "flutter pub get --offline failed (see $PUB_LOG)"

rm -f "$TEST_EXIT_FILE"
(
  cd "$APP" || exit 1
  "$FLUTTER" test --no-pub "$TEST_FILE" -d "$SERIAL" >"$LOG" 2>&1
  printf '%s\n' "$?" >"$TEST_EXIT_FILE"
) &
TEST_PID=$!
record "TEST_STARTED:pid=$TEST_PID:test=$TEST_FILE"

OUTPUT_DEVICE=""
declare -A PULLED=()
PULLED_COUNT=0
OUTPUT_READY=0
ACK_STARTED=0

start_ack_refresher() {
  (
    while [[ ! -f "$TEST_EXIT_FILE" ]]; do
      touch "$RUN_DIR/ack-output-picked-up"
      "$ADB" -s "$SERIAL" push "$RUN_DIR/ack-output-picked-up" \
        "$STAGING/ack-output-picked-up" >/dev/null 2>&1 || true
      adb_shell chmod 666 "$STAGING/ack-output-picked-up" >/dev/null 2>&1 || true
      sleep 2
    done
  ) &
  ACK_PID=$!
}

pull_form() {
  local form_id="$1"
  local target="$FORM_DIR/$form_id.json"
  local temporary="$target.tmp"
  [[ -n "$OUTPUT_DEVICE" ]] || return 1
  rm -f "$temporary"
  "$ADB" -s "$SERIAL" exec-out run-as "$APP_ID" cat \
    "$OUTPUT_DEVICE/$form_id.json" >"$temporary" 2>/dev/null || {
    rm -f "$temporary"
    return 1
  }
  if ! python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' \
    "$temporary" 2>/dev/null; then
    rm -f "$temporary"
    return 1
  fi
  mv "$temporary" "$target"
  return 0
}

for _ in $(seq 1 14400); do
  [[ -f "$TEST_EXIT_FILE" ]] && break
  if [[ -z "$OUTPUT_DEVICE" ]]; then
    OUTPUT_DEVICE="$(grep -o 'CORPUS_OUTPUT_PATH=.*' "$LOG" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r')"
  fi
  if [[ -n "$OUTPUT_DEVICE" ]]; then
    for form_id in "${FORM_IDS[@]}"; do
      [[ -n "${PULLED[$form_id]:-}" ]] && continue
      grep -q "CORPUS_FORM_READY:$form_id:" "$LOG" 2>/dev/null || continue
      if pull_form "$form_id"; then
        PULLED[$form_id]=1
        PULLED_COUNT=$((PULLED_COUNT + 1))
        record "FORM_PULLED:$form_id:bytes=$(stat -c %s "$FORM_DIR/$form_id.json")"
      fi
    done
  fi
  if [[ "$OUTPUT_READY" -eq 0 ]] && grep -q 'CORPUS_OUTPUT_READY' "$LOG" 2>/dev/null; then
    OUTPUT_READY=1
    record "OUTPUT_READY_SEEN:pulled=$PULLED_COUNT/${#FORM_IDS[@]}"
  fi
  if [[ "$OUTPUT_READY" -eq 1 && "$ACK_STARTED" -eq 0 ]]; then
    start_ack_refresher
    ACK_STARTED=1
  fi
  if [[ "$OUTPUT_READY" -eq 1 && "$PULLED_COUNT" -eq "${#FORM_IDS[@]}" ]]; then
    # The test now only waits for the acknowledgement; keep refreshing it.
    for _ in $(seq 1 300); do
      [[ -f "$TEST_EXIT_FILE" ]] && break
      sleep 1
    done
  fi
  sleep 2
done

if [[ -n "$ACK_PID" ]] && kill -0 "$ACK_PID" 2>/dev/null; then
  kill -TERM "$ACK_PID" 2>/dev/null || true
  wait "$ACK_PID" 2>/dev/null || true
fi
ACK_PID=""
if [[ ! -f "$TEST_EXIT_FILE" ]]; then
  if [[ -n "$TEST_PID" ]] && kill -0 "$TEST_PID" 2>/dev/null; then
    kill -TERM "$TEST_PID" 2>/dev/null || true
  fi
  wait "$TEST_PID" 2>/dev/null || true
  TEST_PID=""
  fail "the integration test exceeded the driver bound without an exit code"
fi
wait "$TEST_PID" 2>/dev/null || true
TEST_PID=""
TEST_EXIT="255"
[[ -f "$TEST_EXIT_FILE" ]] && TEST_EXIT="$(cat "$TEST_EXIT_FILE")"
record_exit "$TEST_EXIT" "flutter test --no-pub $TEST_FILE -d $SERIAL"

# Pull any record whose marker raced the test exit; run-as works while the app
# is installed, so a completed record is still recoverable.
for form_id in "${FORM_IDS[@]}"; do
  [[ -n "${PULLED[$form_id]:-}" ]] && continue
  if pull_form "$form_id"; then
    PULLED[$form_id]=1
    PULLED_COUNT=$((PULLED_COUNT + 1))
    record "FORM_PULLED_AFTER_EXIT:$form_id:bytes=$(stat -c %s "$FORM_DIR/$form_id.json")"
  fi
done

if [[ "$TEST_EXIT" -ne 0 ]]; then
  record "RESULT:FAIL:TEST_EXIT=$TEST_EXIT"
  fail "the integration test failed (exit $TEST_EXIT; log: $LOG)"
fi
[[ -f "$TEST_EXIT_FILE" ]] || fail "the integration test never reported an exit code"

for form_id in "${FORM_IDS[@]}"; do
  grep -q "CORPUS_FORM_READY:$form_id:" "$LOG" || fail "marker FORM_READY for $form_id is missing"
  [[ -s "$FORM_DIR/$form_id.json" ]] || fail "prediction file for $form_id is missing"
done
grep -q 'CORPUS_OUTPUT_READY' "$LOG" || fail "marker OUTPUT_READY is missing"
grep -q 'CORPUS_OUTPUT_PICKUP_ACKED' "$LOG" || fail "marker OUTPUT_PICKUP_ACKED is missing"
record "MARKERS_COMPLETE:forms=$PULLED_COUNT"

# ---------------------------------------------------------------------------
# 5. Predictions/scoring seam and privacy checks.
# ---------------------------------------------------------------------------
python3 "$PREDICTIONS_TOOL" \
  --staged-manifest "$STAGED" \
  --forms-dir "$FORM_DIR" \
  --predictions "$PREDICTIONS_JSON" \
  --summary "$SUMMARY_JSON" \
  --device-json "$DEVICE_JSON"
PRED_EXIT=$?
record_exit "$PRED_EXIT" "python3 $PREDICTIONS_TOOL --staged-manifest $STAGED --forms-dir $FORM_DIR --predictions $PREDICTIONS_JSON --summary $SUMMARY_JSON"
[[ "$PRED_EXIT" -eq 0 ]] || fail "prediction validation/merge failed (exit $PRED_EXIT)"

if grep -Fq 'labelText' "$LOG" || grep -Fq 'ocrControl' "$LOG" \
  || grep -Fq '"suggestions"' "$LOG"; then
  fail "the integration log leaks prediction content"
fi
if grep -Eq 'HttpClient|Socket\(|WebSocket|package:http' "$ROOT/apps/feldexa_app/$TEST_FILE"; then
  fail "the integration test references a network API"
fi
record "PRIVACY_LOG_CHECK:PASS"
record "PRIVACY_SOURCE_CHECK:PASS"

# ---------------------------------------------------------------------------
# 6. Evidence set.
# ---------------------------------------------------------------------------
GIT_HEAD="$(git -C "$ROOT" rev-parse HEAD)"
GIT_TREE="$(git -C "$ROOT" rev-parse HEAD^{tree})"
GIT_BRANCH="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
BASE_COMMIT="$(git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null || true)"

EVIDENCE_DIR="$EVIDENCE_DIR" \
RUN_DIR="$RUN_DIR" \
STAGED="$STAGED" \
PREDICTIONS_JSON="$PREDICTIONS_JSON" \
SUMMARY_JSON="$SUMMARY_JSON" \
LOG="$LOG" \
COMMANDS="$COMMANDS" \
DEVICE_JSON="$DEVICE_JSON" \
INPUTS_JSON="$INPUTS_JSON" \
EVIDENCE_JSON="$EVIDENCE_JSON" \
MANIFEST="$MANIFEST" \
CORPUS_ROOT="$CORPUS_ROOT" \
TEST_FILE="$TEST_FILE" \
TEST_EXIT="$TEST_EXIT" \
GIT_HEAD="$GIT_HEAD" \
GIT_TREE="$GIT_TREE" \
GIT_BRANCH="$GIT_BRANCH" \
BASE_COMMIT="$BASE_COMMIT" \
DRIVER="$ROOT/tools/android/fex_corpus_drive.sh" \
python3 - <<'PY'
import hashlib
import json
import os
from datetime import datetime, timezone
from pathlib import Path

env = os.environ
evidence_dir = Path(env["EVIDENCE_DIR"])


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


staged = json.loads(Path(env["STAGED"]).read_text(encoding="utf-8"))
summary = json.loads(Path(env["SUMMARY_JSON"]).read_text(encoding="utf-8"))
device = json.loads(Path(env["DEVICE_JSON"]).read_text(encoding="utf-8"))
commands = [
    line
    for line in Path(env["COMMANDS"]).read_text(encoding="utf-8").splitlines()
    if line.strip()
]
forms = []
for form in staged["forms"]:
    record_path = evidence_dir / "forms" / f"{form['id']}.json"
    forms.append(
        {
            "id": form["id"],
            "family": form["family"],
            "split": form["split"],
            "displayName": form["displayName"],
            "sha256": form["sha256"],
            "sizeBytes": form["sizeBytes"],
            "pageCount": form["pageCount"],
            "localPath": form["localPath"],
            "sourcePath": form["sourcePath"],
            "recordFile": str(record_path.relative_to(evidence_dir)),
            "recordSha256": sha256_file(record_path),
            "recordBytes": record_path.stat().st_size,
        }
    )
inputs = {
    "task": "FEX-DE-CROSSFORM-HARNESS",
    "corpusManifest": {
        "path": env["MANIFEST"],
        "sha256": sha256_file(env["MANIFEST"]),
    },
    "corpusRoot": env["CORPUS_ROOT"],
    "stagedManifest": {
        "path": Path(env["STAGED"]).name,
        "sha256": sha256_file(env["STAGED"]),
    },
    "forms": forms,
    "device": device,
    "test": {
        "file": env["TEST_FILE"],
        "exitCode": int(env["TEST_EXIT"]) if env["TEST_EXIT"].isdigit() else None,
    },
    "driver": {
        "path": env["DRIVER"],
        "sha256": sha256_file(env["DRIVER"]),
        "gitHead": env["GIT_HEAD"],
        "gitTree": env["GIT_TREE"],
    },
}
Path(env["INPUTS_JSON"]).write_text(
    json.dumps(inputs, indent=1, ensure_ascii=False) + "\n", encoding="utf-8"
)

summary_by_id = {form["id"]: form for form in summary["forms"]}
form_evidence = []
for form in forms:
    summary_form = summary_by_id[form["id"]]
    form_evidence.append(
        {
            "id": form["id"],
            "family": form["family"],
            "split": form["split"],
            "pageCount": form["pageCount"],
            "recordSha256": form["recordSha256"],
            "recordBytes": form["recordBytes"],
            "suggestionCount": summary_form["suggestionCount"],
            "labeledCount": summary_form["labeledCount"],
            "ocrUsedCount": summary_form["ocrUsedCount"],
            "typeCounts": summary_form["typeCounts"],
            "ocrControlLines": summary_form["ocrControl"]["lineCount"],
            "timing": summary_form["timing"],
            "memory": summary_form["memory"],
        }
    )
evidence = {
    "task": "FEX-DE-CROSSFORM-HARNESS",
    "status": "PASS",
    "verdict": "PASS",
    "evidenceClass": "EMULATOR",
    "scoring": False,
    "groundTruth": None,
    "generatedAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "branch": env["GIT_BRANCH"],
    "head": env["GIT_HEAD"],
    "tree": env["GIT_TREE"],
    "base": env["BASE_COMMIT"],
    "corpusVersion": staged["corpusVersion"],
    "device": device,
    "commands": commands,
    "forms": form_evidence,
    "artifacts": {
        "inputs": {
            "path": Path(env["INPUTS_JSON"]).name,
            "sha256": sha256_file(env["INPUTS_JSON"]),
        },
        "stagedManifest": {
            "path": Path(env["STAGED"]).name,
            "sha256": sha256_file(env["STAGED"]),
        },
        "predictions": {
            "path": Path(env["PREDICTIONS_JSON"]).name,
            "sha256": sha256_file(env["PREDICTIONS_JSON"]),
        },
        "summary": {
            "path": Path(env["SUMMARY_JSON"]).name,
            "sha256": sha256_file(env["SUMMARY_JSON"]),
        },
        "integrationLog": {
            "path": Path(env["LOG"]).name,
            "sha256": sha256_file(env["LOG"]),
        },
    },
    "totals": summary["totals"],
}
Path(env["EVIDENCE_JSON"]).write_text(
    json.dumps(evidence, indent=1, ensure_ascii=False) + "\n", encoding="utf-8"
)
PY
EVIDENCE_EXIT=$?
record_exit "$EVIDENCE_EXIT" "write evidence manifest"
[[ "$EVIDENCE_EXIT" -eq 0 ]] || fail "cannot write the evidence manifest"

record "RESULT:PASS"
log "FEX-CORPUS DRIVER: PASS evidence=$EVIDENCE_DIR"
exit 0
