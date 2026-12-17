#!/usr/bin/env bash
# Tests for watch-staged-log.sh. Bash 3.2 compatible (macOS and Linux).
set -u

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../.." && pwd)
watcher="$repo_root/skills/privileged-shell/scripts/watch-staged-log.sh"

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/privshell-watch.XXXXXX")
tmpdir=$(cd "$tmpdir" && pwd -P)
writer_pid=''
runner_pid=''
live_watch_pid=''

stop_bg() {
  local pid=${1:-}
  if [[ -n $pid ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
}

cleanup() {
  stop_bg "${writer_pid:-}"
  stop_bg "${runner_pid:-}"
  stop_bg "${live_watch_pid:-}"
  writer_pid=''
  runner_pid=''
  live_watch_pid=''
  rm -rf "$tmpdir"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

dummy="$tmpdir/dummy-task.sh"
cat >"$dummy" <<'EOF'
#!/usr/bin/env bash
printf 'OK: dummy\n'
EOF
chmod +x "$dummy"

passed=0
failed=0

pass() {
  passed=$(( passed + 1 ))
  printf 'ok: %s\n' "$1"
}

fail() {
  failed=$(( failed + 1 ))
  printf 'FAIL: %s\n' "$1"
}

assert_exit() {
  local label=$1 expected=$2 actual=$3
  if [[ $actual == "$expected" ]]; then
    pass "$label (exit $actual)"
  else
    fail "$label: expected exit $expected, got $actual"
  fi
}

assert_contains() {
  local label=$1 haystack=$2 needle=$3
  if [[ $haystack == *"$needle"* ]]; then
    pass "$label"
  else
    fail "$label: missing '$needle'"
    printf '%s\n' "$haystack" | sed 's/^/    | /'
  fi
}

assert_not_contains() {
  local label=$1 haystack=$2 needle=$3
  if [[ $haystack == *"$needle"* ]]; then
    fail "$label: unexpectedly found '$needle'"
  else
    pass "$label"
  fi
}

assert_matches() {
  local label=$1 haystack=$2 pattern=$3
  if printf '%s\n' "$haystack" | grep -Eq -- "$pattern"; then
    pass "$label"
  else
    fail "$label: no line matches '$pattern'"
    printf '%s\n' "$haystack" | sed 's/^/    | /'
  fi
}

last_rc=0
last_out=''
run_watch() {
  local outfile=$1
  shift
  last_rc=0
  last_out=''
  "$watcher" "$@" >"$outfile" 2>&1 || last_rc=$?
  last_out=$(cat "$outfile")
}

launch_writer() {
  local delay=$1 path=$2 line=$3
  (
    sleep "$delay"
    printf '%s\n' "$line" >"$path"
  ) &
  writer_pid=$!
}

# 1. Success marker written after the watcher starts.
printf '\n# 1. success marker\n'
log1="$tmpdir/success.log"
launch_writer 1 "$log1" 'OK: done'
run_watch "$tmpdir/out-success" \
  --log "$log1" --script "$dummy" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 15
wait "$writer_pid" 2>/dev/null || true
writer_pid=''
assert_exit "success exits 0" 0 "$last_rc"
assert_contains "success prints STARTED" "$last_out" "STARTED:"
assert_contains "success prints OUTCOME: SUCCESS" "$last_out" "OUTCOME: SUCCESS"
assert_contains "success prints LOG TAIL" "$last_out" "LOG TAIL:"
assert_contains "success prints EXIT: 0" "$last_out" "EXIT: 0"
assert_contains "success prints marker text" "$last_out" "MARKER: OK: done"
assert_contains "success tail shows log line" "$last_out" "  OK: done"

# 2. Failure marker.
printf '\n# 2. failure marker\n'
log2="$tmpdir/failure.log"
printf 'working\nFAILED: boom\n' >"$log2"
run_watch "$tmpdir/out-failure" \
  --log "$log2" --script "$dummy" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 5
assert_exit "failure exits 1" 1 "$last_rc"
assert_contains "failure prints OUTCOME: FAILURE" "$last_out" "OUTCOME: FAILURE"
assert_contains "failure prints EXIT: 1" "$last_out" "EXIT: 1"

# 3. Existing log without any marker and no running script.
printf '\n# 3. no marker\n'
log3="$tmpdir/no-marker.log"
printf 'still working\n' >"$log3"
run_watch "$tmpdir/out-no-marker" \
  --log "$log3" --script "$dummy" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 10
assert_exit "no marker exits 1" 1 "$last_rc"
assert_contains "no marker prints OUTCOME: NO-MARKER" "$last_out" "OUTCOME: NO-MARKER"
assert_contains "no marker prints EXIT: 1" "$last_out" "EXIT: 1"

# 4. Timeout while waiting for the log to appear.
printf '\n# 4. timeout\n'
log4="$tmpdir/never-created.log"
run_watch "$tmpdir/out-timeout" \
  --log "$log4" --script "$dummy" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 2
assert_exit "timeout exits 3" 3 "$last_rc"
assert_contains "timeout prints OUTCOME: TIMEOUT" "$last_out" "OUTCOME: TIMEOUT"
assert_contains "timeout prints EXIT: 3" "$last_out" "EXIT: 3"

# 5. Unreachable log directory.
printf '\n# 5. unreachable\n'
run_watch "$tmpdir/out-unreachable" \
  --log "$tmpdir/missing-dir/task.log" --script "$dummy" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 5
assert_exit "unreachable exits 4" 4 "$last_rc"
assert_contains "unreachable explains missing directory" "$last_out" "log directory does not exist"

# 6. Usage and validation errors.
printf '\n# 6. usage and validation\n'
run_watch "$tmpdir/out-usage-missing"
assert_exit "missing required args exits 2" 2 "$last_rc"
assert_contains "missing args prints usage" "$last_out" "Usage:"

run_watch "$tmpdir/out-usage-regex" \
  --log "$tmpdir/regex.log" --script "$dummy" \
  --success '[' --failure '^FAILED:' --poll 1 --timeout 5
assert_exit "invalid regex exits 2" 2 "$last_rc"
assert_contains "invalid regex message" "$last_out" "invalid extended regex"

if ! command -v systemctl >/dev/null 2>&1; then
  run_watch "$tmpdir/out-usage-unit" \
    --log "$tmpdir/unit.log" --script "$dummy" \
    --success '^OK:' --failure '^FAILED:' --unit-glob 'apt-batch-*' --poll 1 --timeout 5
  assert_exit "--unit-glob without systemctl exits 2" 2 "$last_rc"
  assert_contains "--unit-glob without systemctl message" "$last_out" "needs systemctl"
else
  printf 'skip: --unit-glob without systemctl (systemctl is installed)\n'
fi

# 7. STARTED line reports size and mtime fields.
printf '\n# 7. STARTED fields\n'
log7="$tmpdir/fields.log"
printf 'OK: ready\n' >"$log7"
run_watch "$tmpdir/out-fields" \
  --log "$log7" --script "$dummy" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 5
assert_exit "STARTED fields run exits 0" 0 "$last_rc"
started_line=$(printf '%s\n' "$last_out" | grep '^STARTED:' | head -n 1)
bytes=$(wc -c <"$log7" | tr -d '[:space:]')
assert_contains "STARTED has size field" "$started_line" "size=${bytes}B "
assert_matches "STARTED has ISO UTC mtime field" "$started_line" \
  ' mtime=[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z '

# 8. Real staged runner: the script runs from a private staged.* temp copy.
printf '\n# 8. staged runner integration\n'
live_root="$tmpdir/tasks"
live_task="$live_root/20260101T000000Z_live-watch"
mkdir -p "$live_task"
live_apply="$live_task/live_apply.sh"
live_revert="$live_task/live_revert.sh"
live_log="$live_task/live_apply.log"
cat >"$live_apply" <<'EOF'
#!/usr/bin/env bash
# Live watcher integration task.
set -Eeuo pipefail

log=${STAGED_LOG:?STAGED_LOG is not set}
task_dir=${STAGED_TASK_DIR:?STAGED_TASK_DIR is not set}
case "$log" in
  "$task_dir"/*) ;;
  *)
    printf 'FAILED: STAGED_LOG is not inside STAGED_TASK_DIR: %s\n' "$log" >&2
    exit 1
    ;;
esac
if [[ -e $log ]]; then
  printf 'FAILED: refusing to overwrite existing log: %s\n' "$log" >&2
  exit 1
fi
printf 'live task started\n' >"$log"
sleep 3
printf 'OK: live\n' >>"$log"
EOF
cat >"$live_revert" <<'EOF'
#!/usr/bin/env bash
# No-op revert for the watcher integration test.
set -Eeuo pipefail
printf 'Revert: nothing to undo.\n'
EOF
chmod +x "$live_apply" "$live_revert"

live_out="$tmpdir/out-live-watch"
runner_out="$tmpdir/out-staged-runner"
"$watcher" --log "$live_log" --script "$live_apply" \
  --success '^OK:' --failure '^FAILED:' --poll 1 --timeout 15 \
  >"$live_out" 2>&1 &
live_watch_pid=$!

STAGED_YES=1 STAGED_ROOT="$live_root" \
  bash "$repo_root/skills/privileged-shell/scripts/staged" apply \
  >"$runner_out" 2>&1 &
runner_pid=$!

live_watch_rc=0
wait "$live_watch_pid" 2>/dev/null || live_watch_rc=$?
live_watch_pid=''
runner_rc=0
wait "$runner_pid" 2>/dev/null || runner_rc=$?
runner_pid=''
live_watch_out=$(cat "$live_out")
assert_exit "live watcher exits 0" 0 "$live_watch_rc"
assert_exit "staged runner exits 0" 0 "$runner_rc"
assert_contains "live watcher prints OUTCOME: SUCCESS" "$live_watch_out" "OUTCOME: SUCCESS"
assert_not_contains "live watcher does not report NO-MARKER" "$live_watch_out" "NO-MARKER"
live_started=$(printf '%s\n' "$live_watch_out" | grep '^STARTED:' | head -n 1)
assert_contains "live watcher prints STARTED" "$live_watch_out" "STARTED:"
assert_not_contains "live STARTED has running pids" "$live_started" "pids=none"
assert_matches "live STARTED pids are numeric" "$live_started" ' pids=[0-9]'
assert_contains "live log has OK marker" "$(cat "$live_log" 2>/dev/null || true)" "OK: live"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
if (( failed > 0 )); then
  exit 1
fi
exit 0
