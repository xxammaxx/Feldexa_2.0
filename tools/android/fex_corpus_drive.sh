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
#   * validates the pulled records and writes `predictions.json` (all per-form
#     records) plus a non-scoring `summary.json`. FEX-DE-METRICS consumes the
#     retained per-form records `evidence/forms/<id>.json`, which the metrics
#     CLI accepts directly as `--run`;
#   * records an evidence directory with the input manifest, hashes, exact
#     commands, exit codes and per-form outputs. A failed run still writes
#     `evidence.json` with status FAIL and the failing exit code.
#
# Run serialization starts the shared ADB server before the drive lock is
# opened, so a cold `adb start-server` daemon cannot inherit the lock fd; the
# admitted permit child closes its inherited copy of that descriptor.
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
#   --device-dir PATH                            device staging directory; passed
#                                                to the test as
#                                                --dart-define=FEX_CORPUS_DEVICE_DIR
#                                                and must match the staged manifest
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
PY_MAINTAINER_COMPUTE_SLOT="$HOME/.local/share/prime-agent/skills/py-maintainer/scripts/compute_slot.py"
LEGACY_COMPUTE_SLOT="$HOME/.agents/skills/pi-maintainer/scripts/compute_slot.py"
DEFAULT_COMPUTE_SLOT="$PY_MAINTAINER_COMPUTE_SLOT"
[[ -f "$DEFAULT_COMPUTE_SLOT" ]] || DEFAULT_COMPUTE_SLOT="$LEGACY_COMPUTE_SLOT"
COMPUTE_SLOT="${FEX_CORPUS_COMPUTE_SLOT:-$DEFAULT_COMPUTE_SLOT}"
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
DEFAULT_STAGING="/data/local/tmp/fex-corpus-fixtures"
STAGING="${FEX_CORPUS_DEVICE_DIR:-$DEFAULT_STAGING}"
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
FAILURE_MESSAGE=""
EVIDENCE_READY=0

usage() {
  sed -n '2,52p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

fail() {
  log "FEX-CORPUS DRIVER: $*"
  FAILURE_MESSAGE="$*"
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

# Optional compile-time recall reconstruction flag. Empty means the production
# default (ON); only the explicit 0|1 build flag is forwarded so the evidence
# records exactly which path ran. `=0` is the explicit disable path.
RECALL_RECONSTRUCTION="${FEX_DE_RECALL_RECONSTRUCTION:-}"
case "$RECALL_RECONSTRUCTION" in
  ''|'0'|'1') ;;
  *) fail "FEX_DE_RECALL_RECONSTRUCTION must be 0 or 1, got '$RECALL_RECONSTRUCTION'" ;;
esac

# Normalize the device staging directory and reject anything the later
# `rm -rf` must never receive: relative paths, `..`/`.` components, `//`,
# the root itself, or characters outside the safe set. Prints the normalized
# path; a non-safe path exits non-zero.
validate_device_dir() {
  local value="$1"
  local component
  while [[ "$value" == */ ]]; do
    value="${value%/}"
  done
  [[ -n "$value" && "$value" == /* ]] || return 1
  [[ "$value" != *//* ]] || return 1
  local components=()
  local IFS='/'
  read -ra components <<<"${value#/}"
  for component in "${components[@]}"; do
    [[ -n "$component" ]] || return 1
    [[ "$component" == "." || "$component" == ".." ]] && return 1
    [[ "$component" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
  done
  printf '%s' "$value"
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
REQUESTED_STAGING="$STAGING"
STAGING="$(validate_device_dir "$REQUESTED_STAGING")" \
  || fail "unsafe device staging directory: $REQUESTED_STAGING"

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
  # Start the shared ADB server before opening the drive lock (P2-1). On a cold
  # start `adb start-server` forks the daemon, which would otherwise inherit
  # fd 9 and hold the lock for the daemon's entire lifetime, making every later
  # run fail with "another corpus drive run holds ...".
  "$ADB" start-server >/dev/null 2>&1 || true
  mkdir -p "$(dirname "$LOCK_FILE")"
  exec 9>"$LOCK_FILE"
  if ! flock --nonblock 9; then
    fail "another corpus drive run holds $LOCK_FILE"
  fi

  [[ -f "$COMPUTE_SLOT" ]] || fail "compute_slot.py not found at $COMPUTE_SLOT"
  export FEX_CORPUS_PERMIT_ADMITTED=1
  exec python3 "$COMPUTE_SLOT" --wait --resource build --resource emulator -- \
    "$ROOT/tools/android/fex_corpus_drive.sh" "${ORIGINAL_ARGS[@]}"
fi

# This branch is the admitted permit child. It inherited the permit parent's
# still-held drive lock. Close the local copy so no adb/flutter process started
# below can inherit it; the parent's descriptor keeps the lock held until this
# child exits.
exec 9>&-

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
TEST_PID_FILE="$RUN_DIR/test.pid"
PUB_LOG="$RUN_DIR/pub-get.log"

mkdir -p "$RUN_DIR" "$EVIDENCE_DIR" "$FORM_DIR"
: >"$COMMANDS"
EVIDENCE_READY=1

TEST_PID=""
ACK_PID=""
DEVICE_BOUND=0
TEST_STARTED=0
CLEANED=0

# Terminate the test's whole process group, not just the wrapper subshell, so
# an orphaned flutter/dart process cannot keep the compute permit or the
# emulator busy after the driver's time bound (P3-4).
kill_test_tree() {
  local pid="${1:-}"
  local attempt
  [[ -n "$pid" ]] || return 0
  if ! kill -TERM -- "-$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    return 0
  fi
  for attempt in $(seq 1 8); do
    kill -0 -- "-$pid" 2>/dev/null || return 0
    sleep 0.25
  done
  kill -KILL -- "-$pid" 2>/dev/null || true
}

cleanup() {
  [[ "$CLEANED" -eq 1 ]] && return
  CLEANED=1
  if [[ -n "$ACK_PID" ]] && kill -0 "$ACK_PID" 2>/dev/null; then
    kill -TERM "$ACK_PID" 2>/dev/null || true
    wait "$ACK_PID" 2>/dev/null || true
  fi
  if [[ -n "$TEST_PID" ]] && kill -0 "$TEST_PID" 2>/dev/null; then
    kill_test_tree "$TEST_PID"
    wait "$TEST_PID" 2>/dev/null || true
  fi
  if [[ "$DEVICE_BOUND" -eq 1 ]]; then
    "$ADB" -s "$SERIAL" shell rm -rf "$STAGING" 2>/dev/null || true
    "$ADB" -s "$SERIAL" shell pm clear "$APP_ID" 2>/dev/null || true
    "$ADB" -s "$SERIAL" shell am force-stop "$APP_ID" 2>/dev/null || true
  fi
}

# A failed run must still leave a machine-readable failure record (P3-5), so
# later diagnosis does not depend on reading three logs by hand.
write_failure_evidence() {
  local status="$1"
  EVIDENCE_DIR="$EVIDENCE_DIR" \
  EVIDENCE_JSON="$EVIDENCE_JSON" \
  STAGED="$STAGED" \
  COMMANDS="$COMMANDS" \
  DEVICE_JSON="$DEVICE_JSON" \
  LOG="$LOG" \
  STATUS="$status" \
  FAILURE_MESSAGE="$FAILURE_MESSAGE" \
  DEVICE_BOUND="$DEVICE_BOUND" \
  TEST_STARTED="$TEST_STARTED" \
  STAGING="$STAGING" \
  TEST_EXIT="${TEST_EXIT:-}" \
  RECALL_RECONSTRUCTION="${RECALL_RECONSTRUCTION:-}" \
  DRIVER="$ROOT/tools/android/fex_corpus_drive.sh" \
  GIT_HEAD_FAIL="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)" \
  GIT_BRANCH_FAIL="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)" \
  python3 - <<'PY'
import hashlib
import json
import os
from datetime import datetime, timezone
from pathlib import Path

env = os.environ


def artifact(path_value):
    path = Path(path_value)
    if not path.is_file():
        return None
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return {
        "path": path.name,
        "sha256": digest.hexdigest(),
        "bytes": path.stat().st_size,
    }


commands = []
commands_path = Path(env["COMMANDS"])
if commands_path.is_file():
    commands = [
        line
        for line in commands_path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]

forms = []
staged_path = Path(env["STAGED"])
if staged_path.is_file():
    try:
        staged = json.loads(staged_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        staged = None
    if isinstance(staged, dict):
        forms = [
            {
                "id": form.get("id"),
                "family": form.get("family"),
                "split": form.get("split"),
                "sha256": form.get("sha256"),
                "sizeBytes": form.get("sizeBytes"),
                "pageCount": form.get("pageCount"),
                "sourcePath": form.get("sourcePath"),
            }
            for form in staged.get("forms", [])
            if isinstance(form, dict)
        ]

device = None
device_path = Path(env["DEVICE_JSON"])
if device_path.is_file():
    try:
        device = json.loads(device_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        device = None

test_exit = env.get("TEST_EXIT", "")
status = env.get("STATUS", "")
record = {
    "task": "FEX-DE-CROSSFORM-HARNESS",
    "status": "FAIL",
    "verdict": "FAIL",
    "evidenceClass": "EMULATOR"
    if env.get("DEVICE_BOUND") == "1" and env.get("TEST_STARTED") == "1"
    else "HOST",
    "scoring": False,
    "groundTruth": None,
    "generatedAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "branch": env.get("GIT_BRANCH_FAIL", ""),
    "head": env.get("GIT_HEAD_FAIL", ""),
    "deviceDirectory": env.get("STAGING", ""),
    "dartDefines": {
        "FEX_DE_RECALL_RECONSTRUCTION": env.get("RECALL_RECONSTRUCTION", "")
        or "default-on",
    },
    "failure": {
        "exitCode": int(status) if status.isdigit() else None,
        "message": env.get("FAILURE_MESSAGE", ""),
        "testExitCode": int(test_exit) if test_exit.isdigit() else None,
    },
    "device": device,
    "commands": commands,
    "forms": forms,
    "artifacts": {
        "driver": artifact(env["DRIVER"]),
        "stagedManifest": artifact(env["STAGED"]),
        "commandsLog": artifact(env["COMMANDS"]),
        "device": artifact(env["DEVICE_JSON"]),
        "integrationLog": artifact(env["LOG"]),
    },
}
Path(env["EVIDENCE_JSON"]).write_text(
    json.dumps(record, indent=1, ensure_ascii=False) + "\n", encoding="utf-8"
)
PY
}

finalize() {
  local status=$?
  if [[ "$status" -ne 0 && "$EVIDENCE_READY" -eq 1 ]]; then
    write_failure_evidence "$status" || true
  fi
  cleanup
  return "$status"
}
trap finalize EXIT
trap 'FAILURE_MESSAGE="interrupted by SIGINT"; exit 130' INT
trap 'FAILURE_MESSAGE="interrupted by SIGTERM"; exit 143' TERM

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

# The test resolves the staging directory from --dart-define; the staged
# manifest must describe the same directory or the evidence chain would claim
# staging the test never consumed (P2-2).
mapfile -t STAGED_DEVICE_ROWS < <(python3 - "$STAGED" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    manifest = json.load(handle)
print(manifest.get("deviceDirectory", ""))
PY
)
STAGED_DEVICE_DIR="${STAGED_DEVICE_ROWS[0]-}"
[[ "$STAGED_DEVICE_DIR" == "$STAGING" ]] \
  || fail "staged manifest deviceDirectory '$STAGED_DEVICE_DIR' != '$STAGING'"
record "STAGED_DEVICE_DIR:$STAGED_DEVICE_DIR"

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
#
# Clear the chosen staging directory and the default one before pushing, so a
# crashed earlier run can never leave fixtures the test might consume (P2-2).
# ---------------------------------------------------------------------------
STALE_DIRS=("$STAGING")
[[ "$DEFAULT_STAGING" != "$STAGING" ]] && STALE_DIRS+=("$DEFAULT_STAGING")
for stale_dir in "${STALE_DIRS[@]}"; do
  "$ADB" -s "$SERIAL" shell rm -rf "$stale_dir" >/dev/null 2>&1 || true
  record "STAGING_CLEARED:$stale_dir"
done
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
record "RECALL_RECONSTRUCTION:${RECALL_RECONSTRUCTION:-default-on}"

rm -f "$TEST_EXIT_FILE" "$TEST_PID_FILE"
# Run the test in its own session (setsid) and pass the staging directory it
# must read; the manifest carries the same value and the test cross-checks it.
# The wrapper writes its own pid first: with job control a `setsid` parent can
# fork, so `$!` is not reliably the session leader whose group we later kill.
TEST_WRAPPER=(
  bash -c '
    pid_file=$1 app=$2 flutter=$3 test_file=$4 serial=$5 device_dir=$6 log=$7 exit_file=$8 recall=$9 capture=${10}
    printf "%s" "$$" >"$pid_file"
    cd "$app" || exit 1
    defines=("--dart-define=FEX_CORPUS_DEVICE_DIR=$device_dir")
    [[ -n "$recall" ]] && defines+=("--dart-define=FEX_DE_RECALL_RECONSTRUCTION=$recall")
    [[ -n "$capture" ]] && defines+=("--dart-define=FEX_CORPUS_OCR_CAPTURE=$capture")
    "$flutter" test --no-pub "$test_file" -d "$serial" "${defines[@]}" >"$log" 2>&1
    printf "%s\n" "$?" >"$exit_file"
  ' _ "$TEST_PID_FILE" "$APP" "$FLUTTER" "$TEST_FILE" "$SERIAL" "$STAGING" "$LOG" "$TEST_EXIT_FILE" "$RECALL_RECONSTRUCTION" "${FEX_CORPUS_OCR_CAPTURE:-}"
)
if command -v setsid >/dev/null 2>&1; then
  setsid "${TEST_WRAPPER[@]}" &
else
  "${TEST_WRAPPER[@]}" &
fi
TEST_PID=$!
for _ in $(seq 1 50); do
  [[ -s "$TEST_PID_FILE" ]] && break
  sleep 0.1
done
if [[ -s "$TEST_PID_FILE" ]]; then
  TEST_PID="$(cat "$TEST_PID_FILE")"
fi
TEST_STARTED=1
record "TEST_STARTED:pid=$TEST_PID:test=$TEST_FILE:device_dir=$STAGING"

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
  kill_test_tree "$TEST_PID"
  wait "$TEST_PID" 2>/dev/null || true
  TEST_PID=""
  fail "the integration test exceeded the driver bound without an exit code"
fi
wait "$TEST_PID" 2>/dev/null || true
TEST_PID=""
TEST_EXIT="255"
[[ -f "$TEST_EXIT_FILE" ]] && TEST_EXIT="$(cat "$TEST_EXIT_FILE")"
RECORDED_RECALL_DEFINE=""
[[ -n "$RECALL_RECONSTRUCTION" ]] && RECORDED_RECALL_DEFINE=" --dart-define=FEX_DE_RECALL_RECONSTRUCTION=$RECALL_RECONSTRUCTION"
record_exit "$TEST_EXIT" "flutter test --no-pub $TEST_FILE -d $SERIAL --dart-define=FEX_CORPUS_DEVICE_DIR=$STAGING$RECORDED_RECALL_DEFINE"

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
RECALL_RECONSTRUCTION="$RECALL_RECONSTRUCTION" \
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
        "dartDefines": {
            "FEX_DE_RECALL_RECONSTRUCTION": env["RECALL_RECONSTRUCTION"]
            or "default-on",
        },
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
