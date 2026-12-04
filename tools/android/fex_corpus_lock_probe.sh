#!/usr/bin/env bash
# FEX-DE-CROSSFORM-HARNESS drive-lock ordering probe.
#
# Reproduces the cold-adb lock leak on an isolated second adb server port. No
# device is queried and no emulator is contacted; only the local adb daemon for
# the probe port is started and stopped.
#
# It runs two orderings against fresh lock files:
#
#   old  open fd 9 + flock  -> adb -P PORT start-server   (must leak fd 9)
#   new  adb -P PORT start-server -> open fd 9 + flock    (must not leak it)
#
# Exit 0 only if the old ordering leaks and the new one does not, so the probe
# cannot pass vacuously. The "new" ordering is the one
# tools/android/fex_corpus_drive.sh uses (P2-1).
#
# Usage: tools/android/fex_corpus_lock_probe.sh [port]
set -uo pipefail

ADB="${FEX_CORPUS_ADB:-$HOME/Android/Sdk/platform-tools/adb}"
PORT="${1:-${FEX_CORPUS_PROBE_PORT:-5038}}"
HOLDER_PID=""

log() { printf '%s\n' "FEX-CORPUS LOCK PROBE: $*"; }

fail() {
  log "FAIL: $*"
  exit 1
}

cleanup() {
  if [[ -n "$HOLDER_PID" ]]; then
    kill -TERM -- "-$HOLDER_PID" 2>/dev/null || kill -TERM "$HOLDER_PID" 2>/dev/null || true
    wait "$HOLDER_PID" 2>/dev/null || true
  fi
  "$ADB" -P "$PORT" kill-server >/dev/null 2>&1 || true
  rm -rf "${TMP:-}"
}
trap cleanup EXIT INT TERM

daemon_pid() {
  pgrep -f -- "^adb .*tcp:$PORT fork-server" | head -1
}

fd_holds_lock() {
  local pid="$1" lock="$2" fd
  for fd in "/proc/$pid/fd"/*; do
    [[ "$(readlink "$fd" 2>/dev/null)" == "$lock" ]] && return 0
  done
  return 1
}

wait_for_daemon() {
  local attempt
  for attempt in $(seq 1 50); do
    if [[ -n "$(daemon_pid)" ]]; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

stop_server() {
  if command -v pgrep >/dev/null 2>&1 && [[ -z "$(daemon_pid)" ]]; then
    return 0
  fi
  "$ADB" -P "$PORT" kill-server >/dev/null 2>&1 || true
  local attempt
  for attempt in $(seq 1 50); do
    [[ -z "$(daemon_pid)" ]] && return 0
    sleep 0.1
  done
  return 1
}

start_holder() {
  local lock="$1" ready="$2" order="$3" pidfile="$4"
  setsid bash -c '
    lock=$1 ready=$2 order=$3 adb=$4 port=$5 pidfile=$6
    printf "%s" "$$" >"$pidfile"
    if [[ "$order" == "new" ]]; then
      "$adb" -P "$port" start-server >/dev/null 2>&1
    fi
    exec 9>"$lock" || exit 1
    flock --nonblock 9 || exit 1
    if [[ "$order" == "old" ]]; then
      "$adb" -P "$port" start-server >/dev/null 2>&1
    fi
    printf ready >"$ready"
    sleep 300
  ' _ "$lock" "$ready" "$order" "$ADB" "$PORT" "$pidfile" &
  local attempt
  for attempt in $(seq 1 50); do
    [[ -f "$ready" ]] && break
    sleep 0.1
  done
  if [[ ! -f "$ready" ]]; then
    [[ -f "$pidfile" ]] && HOLDER_PID="$(cat "$pidfile")"
    fail "holder did not become ready"
  fi
  [[ -f "$pidfile" ]] || fail "holder did not report its pid"
  HOLDER_PID="$(cat "$pidfile")"
  local leader_sid
  leader_sid="$(ps -o sid= -p "$HOLDER_PID" 2>/dev/null | tr -d ' ')"
  [[ "$leader_sid" == "$HOLDER_PID" ]] \
    || fail "holder is not a session leader (sid=$leader_sid pid=$HOLDER_PID)"
}

stop_holder() {
  if [[ -n "$HOLDER_PID" ]]; then
    kill -TERM -- "-$HOLDER_PID" 2>/dev/null || kill -TERM "$HOLDER_PID" 2>/dev/null || true
    wait "$HOLDER_PID" 2>/dev/null || true
  fi
  HOLDER_PID=""
}

lock_is_held() {
  ! flock --nonblock "$1" -c true >/dev/null 2>&1
}

[[ -x "$ADB" ]] || fail "adb not executable: $ADB"
command -v flock >/dev/null 2>&1 || fail "flock is required"
command -v pgrep >/dev/null 2>&1 || fail "pgrep is required"
if command -v ss >/dev/null 2>&1; then
  ss -ltnH "sport = :$PORT" 2>/dev/null | grep -q . \
    && fail "probe port $PORT is already in use"
fi
if [[ -n "$(daemon_pid)" ]]; then
  fail "an adb daemon already listens on probe port $PORT"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/fex-corpus-lock-probe.XXXXXX")" || fail "mktemp failed"
log "isolated adb port=$PORT tmp=$TMP"

# Old ordering: lock first, then a cold adb start.
LOCK_OLD="$TMP/old.lock"
stop_server || fail "cannot ensure a cold adb server on port $PORT"
start_holder "$LOCK_OLD" "$TMP/old.ready" old "$TMP/old.pid"
OLD_DAEMON="$(daemon_pid)"
[[ -n "$OLD_DAEMON" ]] || fail "old ordering did not start an adb daemon"
if fd_holds_lock "$OLD_DAEMON" "$LOCK_OLD"; then
  OLD_LEAK=1
  log "old ordering: daemon $OLD_DAEMON inherited the lock fd (leak reproduced)"
else
  OLD_LEAK=0
  log "old ordering: daemon $OLD_DAEMON does not hold the lock (probe cannot show the defect)"
fi
stop_holder
stop_server || fail "cannot stop the adb server after the old ordering"

# New ordering: start adb first, then take the lock.
LOCK_NEW="$TMP/new.lock"
start_holder "$LOCK_NEW" "$TMP/new.ready" new "$TMP/new.pid"
NEW_DAEMON="$(daemon_pid)"
[[ -n "$NEW_DAEMON" ]] || fail "new ordering did not start an adb daemon"
if fd_holds_lock "$NEW_DAEMON" "$LOCK_NEW"; then
  NEW_LEAK=1
else
  NEW_LEAK=0
fi
if lock_is_held "$LOCK_NEW"; then
  NEW_LOCK_HELD=1
else
  NEW_LOCK_HELD=0
fi
log "new ordering: daemon $NEW_DAEMON holds_lock=$NEW_LEAK lock_exclusive=$NEW_LOCK_HELD"
stop_holder
stop_server || fail "cannot stop the adb server after the new ordering"
if lock_is_held "$LOCK_NEW"; then
  fail "the lock is still held after its holder exited"
fi

if [[ "$OLD_LEAK" -ne 1 ]]; then
  fail "the old ordering did not reproduce the leak; the probe is inconclusive"
fi
if [[ "$NEW_LEAK" -ne 0 ]]; then
  fail "the daemon still holds the lock with the new ordering"
fi
if [[ "$NEW_LOCK_HELD" -ne 1 ]]; then
  fail "the new ordering did not keep the drive lock exclusive"
fi
log "PASS old=leak new=no-leak lock_exclusive=yes"
exit 0
