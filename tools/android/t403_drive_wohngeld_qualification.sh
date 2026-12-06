#!/usr/bin/env bash
# T403 host driver: real Wohngeld-form OCR qualification on the Android emulator.
#
# Run `integration_test/android_wohngeld_qualification_test.dart` only through
# this driver. It admits the run into the shared heavy-work permits, binds the
# emulator by serial/AVD/API/boot, copies the device-owned Wohngeld PDF into an
# app-readable staging directory, verifies its size and SHA-256 on host and
# device, runs the integration test, pulls the run file and the exported PDF
# through `run-as` while the app is installed, scores the run, verifies the
# exported PDF with Poppler and the 1 mm placement tool, and records the
# evidence set. Recognized document text never reaches a log.
#
# The PDF is never committed; it is copied only into the run directory.
#
# Usage (repo root): tools/android/t403_drive_wohngeld_qualification.sh
set -uo pipefail

SERIAL="${T403_SERIAL:-emulator-5554}"
EXPECTED_AVD="${T403_AVD:-T025_Pixel7_API35_KVM_20261115}"
EXPECTED_API="${T403_API:-35}"
ADB="${T403_ADB:-$HOME/Android/Sdk/platform-tools/adb}"
FLUTTER="${T403_FLUTTER:-$HOME/flutter/bin/flutter}"
DART="${T403_DART:-$HOME/flutter/bin/dart}"
PY_MAINTAINER_COMPUTE_SLOT="$HOME/.local/share/prime-agent/skills/py-maintainer/scripts/compute_slot.py"
LEGACY_COMPUTE_SLOT="$HOME/.agents/skills/pi-maintainer/scripts/compute_slot.py"
DEFAULT_COMPUTE_SLOT="$PY_MAINTAINER_COMPUTE_SLOT"
[[ -f "$DEFAULT_COMPUTE_SLOT" ]] || DEFAULT_COMPUTE_SLOT="$LEGACY_COMPUTE_SLOT"
COMPUTE_SLOT="${T403_COMPUTE_SLOT:-$DEFAULT_COMPUTE_SLOT}"
# T403: AGP/JDK image transforms fail with a JDK newer than the Android Studio
# runtime; prefer the studio JBR when the caller did not pin JAVA_HOME.
if [[ -z "${JAVA_HOME:-}" && -x "$HOME/.feldexa-toolchain/studio/android-studio/jbr/bin/java" ]]; then
  export JAVA_HOME="$HOME/.feldexa-toolchain/studio/android-studio/jbr"
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/apps/feldexa_app"
TEST_FILE="integration_test/android_wohngeld_qualification_test.dart"
RUN_DIR="${T403_RUN_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/feldexa-t403-run.XXXXXX")}"
EVIDENCE_DIR="${T403_EVIDENCE_DIR:-$ROOT/../../reports/t403}"
LOG="$RUN_DIR/integration-android-t403.log"
STAGING="/data/local/tmp/t403-fixtures"
APP_ID="de.feldexa.app"
DEVICE_PDF="/sdcard/Download/Wohngeldantrag.pdf"
EXPECTED_SIZE=525339
EXPECTED_SHA="57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463"
PLACEMENT_REQUEST="$RUN_DIR/placement-request.json"
# Opt-in gate for the multiline label repair parity run. The product default
# stays off; the parity run builds with the pass enabled.
LABEL_REPAIR_DEFINE=()
if [[ "${T403_LABEL_REPAIR:-0}" == "1" ]]; then
  LABEL_REPAIR_DEFINE=(--dart-define=FELDEXA_LABEL_REPAIR=true)
  log "T403 LABEL REPAIR: enabled for this build"
fi

# Recall-reconstruction build flag (production default ON). The integration
# test reads the compile-time define from the editor screen. An explicit `=0`
# is forwarded as the disable path; `=1` is forwarded explicitly for evidence;
# an empty value forwards no define so the production default applies.
DART_DEFINES=()
case "${FEX_DE_RECALL_RECONSTRUCTION:-}" in
  '') ;;
  '0') DART_DEFINES+=(--dart-define=FEX_DE_RECALL_RECONSTRUCTION=0) ;;
  '1') DART_DEFINES+=(--dart-define=FEX_DE_RECALL_RECONSTRUCTION=1) ;;
  *) echo "T403 DRIVER: FEX_DE_RECALL_RECONSTRUCTION must be 0 or 1" >&2; exit 1 ;;
esac

TEST_PID=""
ACK_PID=""
TEST_EXIT=255
DEVICE_BOUND=0
CLEANED=0

log() { printf '%s\n' "$*"; }
record() { log "$*"; printf '%s\n' "$*" >>"$SEQUENCE"; }
fail() { log "T403 DRIVER: $*"; exit 1; }
adb_shell() {
  [[ "$DEVICE_BOUND" -eq 1 ]] || return 1
  "$ADB" -s "$SERIAL" shell "$@" 2>/dev/null | tr -d '\r'
}

# Start the shared ADB server before claiming the heavy permit. Otherwise the
# daemon inherits the permit lock fds and keeps the lock alive after the test.
"$ADB" start-server >/dev/null 2>&1 || true

if [[ "${T403_PERMIT_ADMITTED:-0}" != "1" ]]; then
  [[ -f "$COMPUTE_SLOT" ]] || fail "compute_slot.py not found at $COMPUTE_SLOT"
  export T403_PERMIT_ADMITTED=1
  exec python3 "$COMPUTE_SLOT" --wait --resource build --resource emulator -- \
    "$ROOT/tools/android/t403_drive_wohngeld_qualification.sh" "$@"
fi

mkdir -p "$EVIDENCE_DIR" "$RUN_DIR"
SEQUENCE="$RUN_DIR/marker-sequence.txt"
: >"$SEQUENCE"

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
  # A Gradle daemon left as a child of the compute-slot wrapper keeps the
  # heavy lock and the completion notification alive after the test has
  # finished. Stop it explicitly once the test process is gone.
  if [[ -x "$APP/android/gradlew" ]]; then
    ( cd "$APP/android" && ./gradlew --stop >/dev/null 2>&1 || true )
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

# ---------------------------------------------------------------------------
# 1. Device binding.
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
adb_shell setprop log.tag.FeldexaStoreTrace DEBUG >/dev/null || true
record "DEVICE_BOUND:serial=$SERIAL:api=$API:avd=$AVD_NAME"
adb_shell input keyevent KEYCODE_WAKEUP >/dev/null || true
adb_shell wm dismiss-keyguard >/dev/null || true

# ---------------------------------------------------------------------------
# 2. Stage the device-owned source and prove its identity.
# ---------------------------------------------------------------------------
"$ADB" -s "$SERIAL" shell rm -rf "$STAGING" >/dev/null 2>&1 || true
adb_shell mkdir -p "$STAGING"
adb_shell chmod 777 "$STAGING"
adb_shell cp "$DEVICE_PDF" "$STAGING/Wohngeldantrag.pdf" || fail "cannot copy the device-owned Wohngeld PDF"
adb_shell chmod 666 "$STAGING/Wohngeldantrag.pdf"
DEVICE_SIZE="$(adb_shell stat -c %s "$STAGING/Wohngeldantrag.pdf")"
DEVICE_SHA="$(adb_shell sha256sum "$STAGING/Wohngeldantrag.pdf" | awk '{print $1}')"
[[ "$DEVICE_SIZE" == "$EXPECTED_SIZE" ]] || fail "device PDF size $DEVICE_SIZE != $EXPECTED_SIZE"
[[ "$DEVICE_SHA" == "$EXPECTED_SHA" ]] || fail "device PDF SHA-256 $DEVICE_SHA != $EXPECTED_SHA"

"$ADB" -s "$SERIAL" pull "$STAGING/Wohngeldantrag.pdf" "$RUN_DIR/Wohngeldantrag.pdf" >/dev/null 2>&1 \
  || fail "cannot pull the staged PDF"
HOST_SIZE="$(stat -c %s "$RUN_DIR/Wohngeldantrag.pdf")"
HOST_SHA="$(sha256sum "$RUN_DIR/Wohngeldantrag.pdf" | awk '{print $1}')"
[[ "$HOST_SIZE" == "$EXPECTED_SIZE" ]] || fail "host PDF size $HOST_SIZE != $EXPECTED_SIZE"
[[ "$HOST_SHA" == "$EXPECTED_SHA" ]] || fail "host PDF SHA-256 $HOST_SHA != $EXPECTED_SHA"
PAGES="$(pdfinfo "$RUN_DIR/Wohngeldantrag.pdf" 2>/dev/null | awk -F: '/^Pages:/ {gsub(/ /,"",$2); print $2}')"
[[ "$PAGES" == "8" ]] || fail "pdfinfo page count '$PAGES' != 8"
python3 - "$RUN_DIR" "$HOST_SHA" "$HOST_SIZE" "$PAGES" <<'PY'
import json, sys
out, sha, size, pages = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
manifest = {
    "id": "Wohngeldantrag",
    "displayName": "Wohngeldantrag.pdf",
    "sha256": sha,
    "sizeBytes": size,
    "pageCount": pages,
}
with open(f"{out}/t403-manifest.json", "w", encoding="utf-8") as handle:
    json.dump(manifest, handle, indent=1)
    handle.write("\n")
PY
"$ADB" -s "$SERIAL" push "$RUN_DIR/t403-manifest.json" "$STAGING/t403-manifest.json" >/dev/null 2>&1 \
  || fail "cannot stage the manifest"
adb_shell chmod 666 "$STAGING/t403-manifest.json"
record "FIXTURE_VERIFIED:size=$HOST_SIZE:sha256=$HOST_SHA:pages=$PAGES"

# ---------------------------------------------------------------------------
# 3. Resolve dependencies and run the integration test.
# ---------------------------------------------------------------------------
cd "$ROOT"
"$FLUTTER" pub get --offline --directory "$APP" >"$RUN_DIR/pub-get.log" 2>&1 \
  || fail "flutter pub get --offline failed (see $RUN_DIR/pub-get.log)"

cd "$APP"
if [[ -n "${T403_USE_APPLICATION_BINARY:-}" ]]; then
  "$FLUTTER" drive --driver=test_driver/integration_test.dart --target="$TEST_FILE" \
    -d "$SERIAL" --use-application-binary="$T403_USE_APPLICATION_BINARY" --no-pub \
    "${DART_DEFINES[@]}" ${LABEL_REPAIR_DEFINE[@]+"${LABEL_REPAIR_DEFINE[@]}"} >"$LOG" 2>&1 &
else
  "$FLUTTER" test --no-pub "$TEST_FILE" -d "$SERIAL" \
    "${DART_DEFINES[@]}" ${LABEL_REPAIR_DEFINE[@]+"${LABEL_REPAIR_DEFINE[@]}"} >"$LOG" 2>&1 &
fi
TEST_PID=$!
record "RECALL_RECONSTRUCTION:${FEX_DE_RECALL_RECONSTRUCTION:-default-on}"
record "TEST_STARTED:pid=$TEST_PID"

OUTPUT_DEVICE=""
ANALYSIS_PULLED=0
STORE_TRACE_CAPTURED=0
for _ in $(seq 1 720); do
  if ! kill -0 "$TEST_PID" 2>/dev/null; then
    break
  fi
  OUTPUT_DEVICE="$(grep -o 'T403_OUTPUT_PATH=.*' "$LOG" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r')"
  if [[ -n "$OUTPUT_DEVICE" ]] && [[ "$ANALYSIS_PULLED" -eq 0 ]] \
     && grep -q 'T403_ANALYSIS_RUN_WRITTEN' "$LOG" 2>/dev/null; then
    # Pull the analysis snapshot while the app is still installed, so a
    # later review/export failure still leaves the field inventory for the
    # host. This is diagnostic evidence, not the final run file.
    "$ADB" -s "$SERIAL" exec-out run-as "$APP_ID" cat \
      "$OUTPUT_DEVICE/wohngeld-analysis.json" >"$RUN_DIR/wohngeld-analysis.json" 2>/dev/null || true
    if [[ -s "$RUN_DIR/wohngeld-analysis.json" ]]; then
      ANALYSIS_PULLED=1
      record "ANALYSIS_SNAPSHOT_PULLED:bytes=$(stat -c %s "$RUN_DIR/wohngeld-analysis.json")"
    fi
  fi
  if [[ "$STORE_TRACE_CAPTURED" -eq 0 ]] \
     && grep -q 'T071A_DIAG_COMMIT_START' "$LOG" 2>/dev/null; then
    # The review commit hangs inside the native store; capture the native
    # stage trace while the test is still waiting for the save.
    "$ADB" -s "$SERIAL" logcat -d -s FeldexaStoreTrace >"$RUN_DIR/store-trace.txt" 2>/dev/null || true
    STORE_TRACE_CAPTURED=1
  fi
  if [[ -n "$OUTPUT_DEVICE" ]] && grep -q 'T403_RUN_FILE_WRITTEN' "$LOG" 2>/dev/null; then
    break
  fi
  sleep 2
done
[[ -n "$OUTPUT_DEVICE" ]] || fail "the test never reported T403_OUTPUT_PATH (log: $LOG)"
record "OUTPUT_PATH_REPORTED:$OUTPUT_DEVICE"

PULLED_RUN="$RUN_DIR/wohngeld-run.json"
PULLED_PDF="$RUN_DIR/wohngeld-export.pdf"
for _ in $(seq 1 120); do
  if "$ADB" -s "$SERIAL" exec-out run-as "$APP_ID" cat "$OUTPUT_DEVICE/wohngeld-run.json" >"$PULLED_RUN" 2>/dev/null \
     && "$ADB" -s "$SERIAL" exec-out run-as "$APP_ID" cat "$OUTPUT_DEVICE/wohngeld-export.pdf" >"$PULLED_PDF" 2>/dev/null; then
    break
  fi
  sleep 1
done
if [[ ! -s "$PULLED_RUN" ]] || ! python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$PULLED_RUN" 2>/dev/null; then
  rm -f "$PULLED_RUN"
  if [[ -n "$OUTPUT_DEVICE" ]] && [[ ! -s "$RUN_DIR/wohngeld-analysis.json" ]]; then
    "$ADB" -s "$SERIAL" exec-out run-as "$APP_ID" cat \
      "$OUTPUT_DEVICE/wohngeld-analysis.json" >"$RUN_DIR/wohngeld-analysis.json.tmp" 2>/dev/null || true
    if [[ -s "$RUN_DIR/wohngeld-analysis.json.tmp" ]]; then
      mv "$RUN_DIR/wohngeld-analysis.json.tmp" "$RUN_DIR/wohngeld-analysis.json"
      cp "$RUN_DIR/wohngeld-analysis.json" "$EVIDENCE_DIR/" 2>/dev/null || true
      record "ANALYSIS_SNAPSHOT_PULLED:bytes=$(stat -c %s "$RUN_DIR/wohngeld-analysis.json")"
    else
      rm -f "$RUN_DIR/wohngeld-analysis.json.tmp"
    fi
  fi
  fail "cannot pull a valid run file (analysis snapshot: $RUN_DIR/wohngeld-analysis.json)"
fi
[[ -s "$PULLED_PDF" ]] || fail "cannot pull the exported PDF"
python3 - "$PULLED_RUN" <<'PY' || fail "the pulled run file is not valid JSON"
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    json.load(handle)
PY

touch "$RUN_DIR/ack-output-picked-up"
"$ADB" -s "$SERIAL" push "$RUN_DIR/ack-output-picked-up" "$STAGING/ack-output-picked-up" >/dev/null 2>&1 \
  || fail "cannot acknowledge the output pickup"
adb_shell chmod 666 "$STAGING/ack-output-picked-up"
record "OUTPUT_PICKED_UP:run_bytes=$(stat -c %s "$PULLED_RUN"):pdf_bytes=$(stat -c %s "$PULLED_PDF")"

# The test deletes an acknowledgement it finds before its own wait starts and
# then requires a fresh one. The pull and this first push can win that race by
# a few milliseconds; keep refreshing the acknowledgement until the test ends.
(
  while kill -0 "$TEST_PID" 2>/dev/null; do
    touch "$RUN_DIR/ack-output-picked-up"
    "$ADB" -s "$SERIAL" push "$RUN_DIR/ack-output-picked-up" "$STAGING/ack-output-picked-up" >/dev/null 2>&1 || true
    adb_shell chmod 666 "$STAGING/ack-output-picked-up" || true
    sleep 2
  done
) &
ACK_PID=$!

wait "$TEST_PID"
TEST_EXIT=$?
kill -TERM "$ACK_PID" 2>/dev/null || true
wait "$ACK_PID" 2>/dev/null || true
ACK_PID=""
TEST_PID=""
"$ADB" -s "$SERIAL" logcat -d -s FeldexaStoreTrace >"$RUN_DIR/store-trace.txt" 2>/dev/null || true
cd "$ROOT"
record "TEST_EXIT:$TEST_EXIT"
[[ "$TEST_EXIT" -eq 0 ]] || fail "the integration test failed (exit $TEST_EXIT; log: $LOG)"

for marker in T403_FIXTURE_VERIFIED T403_ANALYSIS_READY T403_OCR_CONTROL T403_FILL_COMPLETE T403_EXPORT_VERIFIED T403_RUN_FILE_WRITTEN T403_OUTPUT_PICKUP_ACKED; do
  grep -q "$marker" "$LOG" || fail "marker $marker is missing"
done
record "MARKERS_COMPLETE"

# ---------------------------------------------------------------------------
# 4. Host verification and scoring.
# ---------------------------------------------------------------------------
python3 tools/metrics/pdf_vector_boxes.py \
  --pdf "$RUN_DIR/Wohngeldantrag.pdf" \
  --output "$RUN_DIR/checkbox-gt.json" \
  >"$RUN_DIR/checkbox-gt.log" 2>&1
[[ -s "$RUN_DIR/checkbox-gt.json" ]] || fail "cannot extract the checkbox ground truth"

"$DART" run tools/metrics/wohngeld_qualification.dart \
  --run "$PULLED_RUN" \
  --pdf "$RUN_DIR/Wohngeldantrag.pdf" \
  --checkbox-gt "$RUN_DIR/checkbox-gt.json" \
  --output "$RUN_DIR/wohngeld-qualification.json" \
  --markdown "$RUN_DIR/wohngeld-qualification.md" \
  >"$RUN_DIR/scoring.log" 2>&1
SCORE_EXIT=$?
record "SCORING_EXIT:$SCORE_EXIT"
QUALIFICATION_STATUS=PASS
if [[ "$SCORE_EXIT" -ne 0 ]]; then
  QUALIFICATION_STATUS=FAIL
  record "LABEL_GATE:FAIL"
fi

ARTIFACT_SHA="$(sha256sum "$PULLED_PDF" | awk '{print $1}')"
ARTIFACT_SIZE="$(stat -c %s "$PULLED_PDF")"
ARTIFACT_PAGES="$(pdfinfo "$PULLED_PDF" 2>/dev/null | awk -F: '/^Pages:/ {gsub(/ /,"",$2); print $2}')"
[[ "$ARTIFACT_PAGES" == "8" ]] || fail "exported PDF has $ARTIFACT_PAGES pages, expected 8"
[[ "$(head -c 5 "$PULLED_PDF")" == "%PDF-" ]] || fail "exported artifact is not a PDF"
if LC_ALL=C grep -q '/AcroForm' "$PULLED_PDF"; then fail "exported artifact carries /AcroForm"; fi
record "ARTIFACT:sha256=$ARTIFACT_SHA:bytes=$ARTIFACT_SIZE:pages=$ARTIFACT_PAGES:acroform=0"

python3 - "$PULLED_RUN" "$PLACEMENT_REQUEST" <<'PY' || fail "the run file carries no text leg"
import json, sys
run_path, request_path = sys.argv[1], sys.argv[2]
with open(run_path, encoding="utf-8") as handle:
    run = json.load(handle)
legs = [leg for leg in (run.get("textLeg"),) if leg]
if len(legs) != 1:
    raise SystemExit("expected exactly one text leg")
with open(request_path, "w", encoding="utf-8") as handle:
    json.dump(legs[0], handle)
PY
VALUE_WORD="$(python3 -c 'import json; print(json.load(open(os.environ["PLACEMENT_REQUEST"], encoding="utf-8"))["value"])' 2>/dev/null || python3 - "$PLACEMENT_REQUEST" <<'PY'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["value"])
PY
)"
PAGE_ONE="$(python3 - "$PLACEMENT_REQUEST" <<'PY'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["pageIndex"] + 1)
PY
)"
RECT_MARKER="$(python3 - "$PLACEMENT_REQUEST" <<'PY'
import json, sys
leg = json.load(open(sys.argv[1], encoding="utf-8"))
r = leg["rect"]
print(f"T334_FIELD_RECT:PAGE={leg['pageIndex'] + 1}:"
      f"X_MPT={round(r['x'] * 1000)}:Y_MPT={round(r['y'] * 1000)}:"
      f"W_MPT={round(r['width'] * 1000)}:H_MPT={round(r['height'] * 1000)}")
PY
)"
python3 tools/pdf_verify/placement.py \
  --pdf "$PULLED_PDF" \
  --value-word "$VALUE_WORD" \
  --page "$PAGE_ONE" \
  --field-rect-marker "$RECT_MARKER" \
  >"$RUN_DIR/placement.txt" 2>&1
PLACEMENT_EXIT=$?
record "PLACEMENT_EXIT:$PLACEMENT_EXIT"
[[ "$PLACEMENT_EXIT" -eq 0 ]] || fail "placement verification failed (see $RUN_DIR/placement.txt)"
grep -q 'placement_verdict=PROVEN' "$RUN_DIR/placement.txt" || fail "placement verdict is not PROVEN"
record "PLACEMENT:PROVEN"

EXPORT_TEXT="$(pdftotext -enc UTF-8 "$PULLED_PDF" -)"
for word in "Müller" "24.12.2025" "1234,56"; do
  # Read the full text once: `pdftotext | grep -q` exits early and pipefail
  # reports SIGPIPE (141) although the value was found.
  if grep -Fq "$word" <<<"$EXPORT_TEXT"; then
    record "VALUE_PRESENT:$(printf '%s' "$word" | sha256sum | cut -c1-12)"
  else
    fail "the exported PDF does not carry a filled value"
  fi
done
record "EXPORT_VALUES:PASS"

cd "$ROOT"
"$FLUTTER" analyze --no-pub >"$RUN_DIR/analyze.log" 2>&1
ANALYZE_EXIT=$?
[[ "$ANALYZE_EXIT" -eq 0 ]] || fail "flutter analyze failed"
"$DART" format --output=none --set-exit-if-changed \
  apps/feldexa_app/integration_test/android_wohngeld_qualification_test.dart \
  tools/metrics/wohngeld_qualification.dart >"$RUN_DIR/format.log" 2>&1
FORMAT_EXIT=$?
[[ "$FORMAT_EXIT" -eq 0 ]] || fail "dart format drift"
record "STATIC_GATES:analyze=0:format=0"

for needle in "Müller" "Geburtsdatum" "Wohngeldberechtigte" "Antrag auf Wohngeld"; do
  if grep -Fq "$needle" "$LOG"; then
    fail "the integration log leaks recognized text"
  fi
done
record "PRIVACY_LOG_CHECK:PASS"
if grep -Eq 'HttpClient|Socket\(|WebSocket|package:http' apps/feldexa_app/integration_test/android_wohngeld_qualification_test.dart; then
  fail "the integration test references a network API"
fi
record "PRIVACY_SOURCE_CHECK:PASS"

# ---------------------------------------------------------------------------
# 5. Evidence set.
# ---------------------------------------------------------------------------
cp "$LOG" "$RUN_DIR/marker-sequence.txt" "$RUN_DIR/wohngeld-run.json" \
   "$RUN_DIR/wohngeld-export.pdf" "$RUN_DIR/wohngeld-qualification.json" \
   "$RUN_DIR/wohngeld-qualification.md" "$RUN_DIR/placement.txt" \
   "$RUN_DIR/scoring.log" "$RUN_DIR/t403-manifest.json" \
   "$RUN_DIR/checkbox-gt.json" "$EVIDENCE_DIR/" 2>/dev/null || true
{
  echo "device_serial=$SERIAL"
  echo "avd=$AVD_NAME"
  echo "api=$API"
  echo "boot_completed=$BOOT"
  echo "qemu=$QEMU"
  echo "source_pdf_sha256=$HOST_SHA"
  echo "source_pdf_bytes=$HOST_SIZE"
  echo "artifact_sha256=$ARTIFACT_SHA"
  echo "artifact_bytes=$ARTIFACT_SIZE"
  echo "git_head=$(git -C "$ROOT" rev-parse HEAD)"
  echo "git_tree=$(git -C "$ROOT" rev-parse HEAD^{tree})"
} >"$RUN_DIR/device-binding.txt"
cp "$RUN_DIR/device-binding.txt" "$EVIDENCE_DIR/" 2>/dev/null || true

if [[ "$QUALIFICATION_STATUS" != "PASS" ]]; then
  record "RESULT:FAIL_LABEL_GATE"
  log "T403 DRIVER: FAIL (label gate; test, scoring, export, placement and static checks recorded separately)"
  exit 1
fi
record "RESULT:PASS"
log "T403 DRIVER: PASS"
exit 0
