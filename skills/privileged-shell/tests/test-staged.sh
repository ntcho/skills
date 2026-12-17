#!/usr/bin/env bash
# Tests for scripts/staged. Bash 3.2 compatible; no dependencies beyond coreutils.
set -u

test_dir=$(cd "$(dirname -- "$0")" && pwd)
skill_dir=$(cd "$test_dir/.." && pwd)
STAGED="$skill_dir/scripts/staged"

TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/privshell-test.XXXXXX") || exit 1
TMPROOT=$(cd "$TMPROOT" && pwd -P)
cleanup() {
  rm -rf "$TMPROOT"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

pass_count=0
fail_count=0
ok() {
  pass_count=$((pass_count + 1))
  printf 'ok - %s\n' "$1"
}
fail() {
  fail_count=$((fail_count + 1))
  printf 'FAIL - %s\n' "$1" >&2
  if [ "$#" -ge 2 ] && [ -n "$2" ]; then
    printf '       %s\n' "$2" >&2
  fi
}

assert_status() {
  local desc=$1 expected=$2 actual=$3 detail=${4:-}
  if [ "$actual" -eq "$expected" ]; then
    ok "$desc"
  else
    fail "$desc" "expected exit $expected, got $actual${detail:+; $detail}"
  fi
}

assert_contains() {
  local desc=$1 hay=$2 needle=$3
  case "$hay" in
    *"$needle"*) ok "$desc" ;;
    *) fail "$desc" "expected to contain: $needle" ;;
  esac
}

assert_not_contains() {
  local desc=$1 hay=$2 needle=$3
  case "$hay" in
    *"$needle"*) fail "$desc" "unexpectedly contains: $needle" ;;
    *) ok "$desc" ;;
  esac
}

assert_eq() {
  local desc=$1 actual=$2 expected=$3
  if [ "$actual" = "$expected" ]; then
    ok "$desc"
  else
    fail "$desc" "expected [$expected], got [$actual]"
  fi
}

assert_file_exists() {
  local desc=$1 path=$2
  if [ -f "$path" ]; then
    ok "$desc"
  else
    fail "$desc" "file not found: $path"
  fi
}

assert_file_absent() {
  local desc=$1 path=$2
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    ok "$desc"
  else
    fail "$desc" "file should not exist: $path"
  fi
}

line_containing() {
  local hay=$1 needle=$2 line
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      *"$needle"*)
        printf '%s\n' "$line"
        return 0
        ;;
    esac
  done <<EOF
$hay
EOF
  return 1
}

line_number_containing() {
  local hay=$1 needle=$2 line i=0
  while IFS= read -r line || [ -n "$line" ]; do
    i=$((i + 1))
    case "$line" in
      *"$needle"*)
        printf '%s\n' "$i"
        return 0
        ;;
    esac
  done <<EOF
$hay
EOF
  printf '0\n'
  return 1
}

trim_spaces() {
  local s=$1
  while :; do
    case "$s" in
      ' '*) s=${s# } ;;
      *) break ;;
    esac
  done
  printf '%s\n' "$s"
}

CAP_OUT=''
CAP_STATUS=0
run_cmd() {
  CAP_OUT=$("$@" 2>&1)
  CAP_STATUS=$?
}

make_script() {
  local path=$1 mode=$2 label=$3
  cat > "$path" <<EOF
#!/usr/bin/env bash
# ${mode} fixture task ${label}.
# First description line.
# Second description line.
# Third description line is displayed.
set -Eeuo pipefail
log=\${STAGED_LOG:?STAGED_LOG not set}
if [ -e "\$log" ]; then
  printf 'FAILED: log already exists: %s\\n' "\$log"
  exit 1
fi
src=\${BASH_SOURCE[0]:-\$0}
{
  printf 'mode=%s\\n' "\${STAGED_MODE:-}"
  printf 'task_dir=%s\\n' "\${STAGED_TASK_DIR:-}"
  printf 'script_path=%s\\n' "\${STAGED_SCRIPT_PATH:-}"
  printf 'log_path=%s\\n' "\$log"
  printf 'source=%s\\n' "\$src"
  printf 'cwd=%s\\n' "\$PWD"
  printf 'umask=%s\\n' "\$(umask)"
  printf 'OK: %s fixture\\n' "\${STAGED_MODE:-unknown}"
} > "\$log"
cat "\$log"
EOF
  chmod 700 "$path"
}

make_task() {
  local root=$1 name=$2 apply_stamp=$3 revert_stamp=$4 dir
  dir="$root/$name"
  mkdir -p "$dir"
  chmod 700 "$dir"
  make_script "$dir/${name}_apply.sh" apply "$name"
  touch -t "$apply_stamp" "$dir/${name}_apply.sh" || exit 1
  make_script "$dir/${name}_revert.sh" revert "$name"
  touch -t "$revert_stamp" "$dir/${name}_revert.sh" || exit 1
}

write_script() {
  local path=$1
  cat > "$path"
  chmod 700 "$path"
}

# ------------------------------------------------------------ list behavior --

root="$TMPROOT/listroot"
make_task "$root" "20200101T000100Z_alpha" "202001010001.00" "202001010001.00"
make_task "$root" "20200101T000200Z_beta" "202001010002.00" "202001010002.00"
# Name timestamp is earlier, but its apply script mtime is newest.
make_task "$root" "20190101T000000Z_gamma" "202001010003.00" "202001010003.00"
printf 'OK: previous run\n' > "$root/20200101T000100Z_alpha/20200101T000100Z_alpha_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 bash "$STAGED" list
assert_status "list exits 0" 0 "$CAP_STATUS"
assert_contains "list header has created (UTC)" "$CAP_OUT" "created (UTC)"
assert_contains "list header has age" "$CAP_OUT" "age"
assert_contains "list header has applied" "$CAP_OUT" "applied"
assert_contains "list header has task" "$CAP_OUT" "task"

gamma_line=$(line_number_containing "$CAP_OUT" "20190101T000000Z_gamma")
beta_line=$(line_number_containing "$CAP_OUT" "20200101T000200Z_beta")
alpha_line=$(line_number_containing "$CAP_OUT" "20200101T000100Z_alpha")
if [ "$gamma_line" -gt 0 ] && [ "$gamma_line" -lt "$beta_line" ] && [ "$beta_line" -lt "$alpha_line" ]; then
  ok "list sorts newest first by script mtime"
else
  fail "list sorts newest first by script mtime" "line numbers gamma=$gamma_line beta=$beta_line alpha=$alpha_line"
fi
gamma_row=$(line_containing "$CAP_OUT" "20190101T000000Z_gamma")
alpha_row=$(line_containing "$CAP_OUT" "20200101T000100Z_alpha")
assert_contains "list marks task with apply log applied" "$alpha_row" " yes "
assert_contains "list marks task without apply log not applied" "$gamma_row" " no "
assert_contains "list row starts with index column" "$(line_containing "$CAP_OUT" "gamma")" "1 "

missing_root="$TMPROOT/no-such-root"
run_cmd env STAGED_ROOT="$missing_root" bash "$STAGED" list
assert_status "list with missing root exits 0" 0 "$CAP_STATUS"
assert_contains "list with missing root explains" "$CAP_OUT" "No tasks: $missing_root"

empty_root="$TMPROOT/emptyroot"
mkdir -p "$empty_root"
run_cmd env STAGED_ROOT="$empty_root" bash "$STAGED" list
assert_status "list with empty root exits 0" 0 "$CAP_STATUS"
assert_contains "list with empty root prints header" "$CAP_OUT" "created (UTC)"
assert_not_contains "list with empty root has no task rows" "$CAP_OUT" "20200101T"

run_cmd env STAGED_ROOT="$missing_root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "apply with missing root fails"
else
  fail "apply with missing root fails" "exit status was 0"
fi
assert_contains "apply missing root error is clear" "$CAP_OUT" "task root not found"

run_cmd env STAGED_ROOT="$missing_root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" revert
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "revert with missing root fails"
else
  fail "revert with missing root fails" "exit status was 0"
fi
assert_contains "revert missing root error is clear" "$CAP_OUT" "task root not found"

run_cmd env STAGED_ROOT="$empty_root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "apply with no tasks fails"
else
  fail "apply with no tasks fails" "exit status was 0"
fi
assert_contains "apply no tasks error is clear" "$CAP_OUT" "no tasks found"

# ---------------------------------------------------------- dry-run / apply --

root="$TMPROOT/dryroot"
make_task "$root" "20200101T000100Z_drytask" "202001010001.00" "202001010001.00"
dry_log="$root/20200101T000100Z_drytask/20200101T000100Z_drytask_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 COLUMNS=200 bash "$STAGED" apply -n
assert_status "dry-run exits 0 without a tty" 0 "$CAP_STATUS"
assert_contains "dry-run shows SHA256 label" "$CAP_OUT" "SHA256:   "
assert_contains "dry-run shows task dir" "$CAP_OUT" "Task dir: $root/20200101T000100Z_drytask"
assert_contains "dry-run shows original script path" "$CAP_OUT" "Script:   $root/20200101T000100Z_drytask/20200101T000100Z_drytask_apply.sh"
assert_contains "dry-run shows Log path" "$CAP_OUT" "Log:      $dry_log"
assert_contains "dry-run shows Created local time" "$CAP_OUT" "Created:  2020-01-01 00:01"
title_line=$(line_containing "$CAP_OUT" "· drytask")
assert_contains "dry-run title has readable task name" "$title_line" "· drytask"
assert_not_contains "dry-run title drops timestamp prefix" "$title_line" "20200101T000100Z"
assert_contains "dry-run shows first description line" "$CAP_OUT" "First description line."
assert_contains "dry-run shows second description line" "$CAP_OUT" "Second description line."
assert_contains "dry-run shows full description" "$CAP_OUT" "Third description line is displayed."
assert_contains "dry-run shows key line" "$CAP_OUT" "Enter run · d details · any other key aborts"
assert_not_contains "dry-run does not say Press Enter" "$CAP_OUT" "Press Enter"
assert_not_contains "dry-run does not say type y" "$CAP_OUT" "type y"
assert_not_contains "dry-run shows no applied line when not applied" "$CAP_OUT" "Already applied"
assert_not_contains "dry-run writes no color codes when not a tty" "$CAP_OUT" "$(printf '\033')"
assert_file_absent "dry-run does not execute script" "$dry_log"
hash_line=$(line_containing "$CAP_OUT" "SHA256:")
hash_value=$(trim_spaces "${hash_line#*SHA256:}")
assert_eq "dry-run prints a 64-character SHA-256" "${#hash_value}" "64"

root="$TMPROOT/applyroot"
make_task "$root" "20200101T000100Z_applytask" "202001010001.00" "202001010001.00"
task_dir="$root/20200101T000100Z_applytask"
orig_script="$task_dir/20200101T000100Z_applytask_apply.sh"
apply_log="$task_dir/20200101T000100Z_applytask_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply
assert_status "apply with STAGED_YES=1 exits 0" 0 "$CAP_STATUS"
assert_contains "apply output shows SHA256" "$CAP_OUT" "SHA256:   "
assert_contains "apply output shows script marker" "$CAP_OUT" "OK: apply fixture"
assert_file_exists "apply creates log in task dir" "$apply_log"
log_body=$(cat "$apply_log")
assert_contains "apply exports STAGED_TASK_DIR" "$log_body" "task_dir=$task_dir"
assert_contains "apply exports STAGED_LOG" "$log_body" "log_path=$apply_log"
assert_contains "apply exports STAGED_SCRIPT_PATH" "$log_body" "script_path=$orig_script"
assert_contains "apply exports STAGED_MODE=apply" "$log_body" "mode=apply"
assert_contains "child cwd is task dir" "$log_body" "cwd=$task_dir"
assert_contains "child umask defaults to 0077" "$log_body" "umask=0077"
source_line=$(line_containing "$log_body" "source=")
source_path=${source_line#source=}
assert_not_contains "apply does not execute original path" "$source_path" "$orig_script"
assert_contains "apply executes private staged copy" "$source_path" "/staged."
copy_dir=$(dirname -- "$source_path")
if [ ! -d "$copy_dir" ]; then
  ok "private copy directory is cleaned up"
else
  fail "private copy directory is cleaned up" "$copy_dir still exists"
fi

root="$TMPROOT/nottyroot"
make_task "$root" "20200101T000100Z_notty" "202001010001.00" "202001010001.00"
notty_log="$root/20200101T000100Z_notty/20200101T000100Z_notty_apply.log"
CAP_OUT=$(env STAGED_ROOT="$root" STAGED_YES=0 bash "$STAGED" apply < /dev/null 2>&1)
CAP_STATUS=$?
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "non-tty without -y fails"
else
  fail "non-tty without -y fails" "exit status was 0"
fi
assert_contains "non-tty failure explains need for -y" "$CAP_OUT" "not a terminal"
assert_file_absent "non-tty failure does not run script" "$notty_log"

# ------------------------------------------------------------- selectors ----

root="$TMPROOT/selroot"
make_task "$root" "20200101T000100Z_first" "202001010001.00" "202001010001.00"
make_task "$root" "20200101T000200Z_second" "202001010002.00" "202001010002.00"
first_dir="$root/20200101T000100Z_first"
second_dir="$root/20200101T000200Z_second"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply 2
assert_status "apply numeric selector exits 0" 0 "$CAP_STATUS"
assert_contains "apply numeric selector picks second row" "$CAP_OUT" "Script:   $first_dir/20200101T000100Z_first_apply.sh"
assert_file_exists "numeric selector ran the selected task" "$first_dir/20200101T000100Z_first_apply.log"
assert_file_absent "numeric selector did not run the other task" "$second_dir/20200101T000200Z_second_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply second
assert_status "apply substring selector exits 0" 0 "$CAP_STATUS"
assert_contains "apply substring selector picks matching task" "$CAP_OUT" "Script:   $second_dir/20200101T000200Z_second_apply.sh"
assert_file_exists "substring selector ran the selected task" "$second_dir/20200101T000200Z_second_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply does-not-exist
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "unknown selector fails"
else
  fail "unknown selector fails" "exit status was 0"
fi
assert_contains "unknown selector error is clear" "$CAP_OUT" "no task matches selector"

# ---------------------------------------------------------------- revert ----

root="$TMPROOT/revroot"
make_task "$root" "20200101T000100Z_old" "202001010001.00" "202001010001.00"
make_task "$root" "20200101T000200Z_mid" "202001010002.00" "202001010002.00"
make_task "$root" "20200101T000300Z_new" "202001010003.00" "202001010003.00"
printf 'OK: old apply\n' > "$root/20200101T000100Z_old/20200101T000100Z_old_apply.log"
printf 'OK: mid apply\n' > "$root/20200101T000200Z_mid/20200101T000200Z_mid_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" revert
assert_status "revert without selector exits 0" 0 "$CAP_STATUS"
assert_contains "revert picks newest applied task" "$CAP_OUT" "revert · mid"
assert_file_exists "revert creates revert log" "$root/20200101T000200Z_mid/20200101T000200Z_mid_revert.log"
assert_contains "revert sets STAGED_MODE=revert" "$(cat "$root/20200101T000200Z_mid/20200101T000200Z_mid_revert.log")" "mode=revert"
assert_file_absent "revert does not pick newer unapplied task" "$root/20200101T000300Z_new/20200101T000300Z_new_revert.log"
assert_file_absent "revert does not pick older applied task" "$root/20200101T000100Z_old/20200101T000100Z_old_revert.log"

root="$TMPROOT/fallbackroot"
make_task "$root" "20200101T000100Z_old" "202001010001.00" "202001010001.00"
make_task "$root" "20200101T000200Z_new" "202001010002.00" "202001010002.00"
run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" revert
assert_status "revert fallback exits 0" 0 "$CAP_STATUS"
assert_contains "revert fallback warns" "$CAP_OUT" "warning: no applied task found"
assert_contains "revert fallback picks newest revert task" "$CAP_OUT" "revert · new"
assert_file_exists "revert fallback creates revert log" "$root/20200101T000200Z_new/20200101T000200Z_new_revert.log"

# -------------------------------------------------------- approval integrity -

root="$TMPROOT/introot"
task="20200101T000100Z_race"
mkdir -p "$root/$task"
chmod 700 "$root/$task"
race_script="$root/$task/${task}_apply.sh"
cat > "$race_script" <<'EOF'
#!/usr/bin/env bash
# Integrity race fixture version one.
set -Eeuo pipefail
printf 'started\n'
sleep 2
printf 'V1\n'
log=${STAGED_LOG:?STAGED_LOG not set}
printf 'OK: v1\n' > "$log"
EOF
chmod 700 "$race_script"
race_out="$TMPROOT/integrity.out"
env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply > "$race_out" 2>&1 &
race_pid=$!
waited=0
seen_started=0
while [ "$waited" -lt 15 ]; do
  if grep -q '^started$' "$race_out" 2>/dev/null; then
    seen_started=1
    break
  fi
  sleep 1
  waited=$((waited + 1))
done
if [ "$seen_started" -eq 1 ]; then
  ok "integrity fixture started"
else
  fail "integrity fixture started" "did not see started in output"
fi
# Overwrite the original script after approval/display while the copy sleeps.
cat > "$race_script" <<'EOF'
#!/usr/bin/env bash
# Integrity race fixture version two.
set -Eeuo pipefail
printf 'V2\n'
log=${STAGED_LOG:?STAGED_LOG not set}
printf 'OK: v2\n' > "$log"
EOF
chmod 700 "$race_script"
wait "$race_pid"
race_rc=$?
race_body=$(cat "$race_out")
assert_status "integrity race run exits 0" 0 "$race_rc"
assert_contains "integrity run executes approved V1 copy" "$race_body" "V1"
assert_not_contains "integrity run ignores changed original V2" "$race_body" "V2"

# ----------------------------------------------------------- shared umask ----

root="$TMPROOT/umaskroot"
make_task "$root" "20200101T000100Z_default" "202001010001.00" "202001010001.00"
make_task "$root" "20200101T000200Z_shared" "202001010002.00" "202001010002.00"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply default
assert_status "default umask apply exits 0" 0 "$CAP_STATUS"
assert_contains "default child umask is 0077" \
  "$(cat "$root/20200101T000100Z_default/20200101T000100Z_default_apply.log")" "umask=0077"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=1 bash "$STAGED" apply shared
assert_status "shared umask apply exits 0" 0 "$CAP_STATUS"
assert_contains "STAGED_SHARED=1 child umask is 0027" \
  "$(cat "$root/20200101T000200Z_shared/20200101T000200Z_shared_apply.log")" "umask=0027"

# ------------------------------------------- BASH_SOURCE copy-back compat ----

root="$TMPROOT/compatroot"
task="20200101T000100Z_legacycopy"
mkdir -p "$root/$task"
chmod 700 "$root/$task"
compat_script="$root/$task/${task}_apply.sh"
cat > "$compat_script" <<'EOF'
#!/usr/bin/env bash
# Legacy fixture that derives its log from BASH_SOURCE.
set -Eeuo pipefail
base=${BASH_SOURCE[0]%.sh}
log="$base.log"
if [ -e "$log" ]; then
  printf 'FAILED: log already exists\n'
  exit 1
fi
printf 'OK: legacy derived log\n' > "$log"
printf 'new content\n' > "$(dirname -- "${BASH_SOURCE[0]}")/existing.txt"
EOF
chmod 700 "$compat_script"
printf 'old content\n' > "$root/$task/existing.txt"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply legacycopy
assert_status "BASH_SOURCE compat run exits 0" 0 "$CAP_STATUS"
assert_file_exists "new temp-dir file is copied back to task dir" "$root/$task/${task}_apply.log"
assert_contains "copied-back log has marker" "$(cat "$root/$task/${task}_apply.log")" "OK: legacy derived log"
assert_eq "copy-back does not overwrite existing task file" "$(cat "$root/$task/existing.txt")" "old content"

# Old-style revert derives its dir from BASH_SOURCE and reads pre-existing state.
root="$TMPROOT/oldrevertroot"
task="20200101T000100Z_oldrevert"
make_task "$root" "$task" "202001010001.00" "202001010001.00"
printf 'state-from-task-dir\n' > "$root/$task/state.txt"
printf 'OK: apply\n' > "$root/$task/${task}_apply.log"
cat > "$root/$task/${task}_revert.sh" <<'EOF'
#!/usr/bin/env bash
# Old-style revert reading state from BASH_SOURCE directory.
set -Eeuo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
state=$(cat "$here/state.txt")
if [ "$state" != "state-from-task-dir" ]; then
  printf 'FAILED: unexpected state: %s\n' "$state"
  exit 1
fi
base=${BASH_SOURCE[0]%.sh}
log_path="$base.log"
if [ -e "$log_path" ]; then
  printf 'FAILED: log already exists\n'
  exit 1
fi
printf 'OK: old revert read %s\n' "$state" > "$log_path"
cat "$log_path"
EOF
chmod 700 "$root/$task/${task}_revert.sh"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" revert
assert_status "old-style revert via staged exits 0" 0 "$CAP_STATUS"
assert_contains "old-style revert read state from task dir" "$CAP_OUT" "OK: old revert read state-from-task-dir"
assert_file_exists "old-style revert log is copied back" "$root/$task/${task}_revert.log"
assert_contains "copied-back old-style revert log has state" \
  "$(cat "$root/$task/${task}_revert.log")" "state-from-task-dir"

# ------------------------------------------------ terminal sanitization ------

root="$TMPROOT/escroot"
esc=$(printf '\033')
task="20200101T000100Z_${esc}[31mred${esc}[0m"
mkdir -p "$root/$task"
chmod 700 "$root/$task"
esc_script="$root/$task/${task}_apply.sh"
{
  printf '#!/usr/bin/env bash\n'
  printf '# quiet %s[32mgreen text%s[0m\n' "$esc" "$esc"
  printf 'set -Eeuo pipefail\n'
  printf '%s\n' "printf 'OK: sanitized\\n' > \"\$STAGED_LOG\""
} > "$esc_script"
chmod 700 "$esc_script"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 bash "$STAGED" apply -n red
assert_status "dry-run with control chars exits 0" 0 "$CAP_STATUS"
assert_not_contains "printed fields contain no raw ESC" "$CAP_OUT" "$esc"
assert_contains "sanitized task name keeps readable text" "$CAP_OUT" "red"
assert_contains "sanitized description keeps readable text" "$CAP_OUT" "green text"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 bash "$STAGED" apply -n --show red
assert_status "dry-run --show with control chars exits 0" 0 "$CAP_STATUS"
assert_not_contains "--show output contains no raw ESC" "$CAP_OUT" "$esc"
assert_contains "--show uses cat -v for control chars" "$CAP_OUT" "^["
assert_contains "--show keeps readable script content" "$CAP_OUT" "green text"

# --------------------------------------------- --expect and --show ---------

root="$TMPROOT/expectroot"
make_task "$root" "20200101T000100Z_expect" "202001010001.00" "202001010001.00"
expect_dir="$root/20200101T000100Z_expect"
expect_log="$expect_dir/20200101T000100Z_expect_apply.log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 bash "$STAGED" apply -n
assert_status "expect hash lookup dry-run exits 0" 0 "$CAP_STATUS"
expect_hash_line=$(line_containing "$CAP_OUT" "SHA256:")
expect_hash_value=$(trim_spaces "${expect_hash_line#*SHA256:}")
expect_hash_upper=$(printf '%s' "$expect_hash_value" | LC_ALL=C tr 'a-f' 'A-F')
run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply --expect "$expect_hash_upper"
assert_status "apply with matching --expect (uppercase) exits 0" 0 "$CAP_STATUS"
assert_file_exists "matching --expect runs script" "$expect_log"

root="$TMPROOT/expectbadroot"
make_task "$root" "20200101T000100Z_badexpect" "202001010001.00" "202001010001.00"
bad_log="$root/20200101T000100Z_badexpect/20200101T000100Z_badexpect_apply.log"
wrong_hash="0000000000000000000000000000000000000000000000000000000000000000"
run_cmd env STAGED_ROOT="$root" STAGED_YES=0 STAGED_SHARED=0 bash "$STAGED" apply --expect "$wrong_hash"
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "--expect mismatch fails"
else
  fail "--expect mismatch fails" "exit status was 0"
fi
assert_contains "--expect mismatch reports mismatch" "$CAP_OUT" "SHA-256 mismatch"
assert_not_contains "--expect mismatch fails before prompting" "$CAP_OUT" "not a terminal"
assert_file_absent "--expect mismatch does not run script" "$bad_log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply --expect not-a-hash
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "--expect rejects non-hex value"
else
  fail "--expect rejects non-hex value" "exit status was 0"
fi
assert_contains "--expect malformed error is clear" "$CAP_OUT" "64 hex"
assert_file_absent "--expect malformed does not run script" "$bad_log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply --expect 1234
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "--expect rejects wrong-length value"
else
  fail "--expect rejects wrong-length value" "exit status was 0"
fi
assert_file_absent "--expect wrong length does not run script" "$bad_log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply --expect
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "--expect without value fails"
else
  fail "--expect without value fails" "exit status was 0"
fi
assert_file_absent "--expect missing value does not run script" "$bad_log"

root="$TMPROOT/showroot"
make_task "$root" "20200101T000100Z_show" "202001010001.00" "202001010001.00"
run_cmd env STAGED_ROOT="$root" STAGED_YES=0 bash "$STAGED" apply -n --show
assert_status "dry-run --show exits 0" 0 "$CAP_STATUS"
assert_contains "--show prints content header" "$CAP_OUT" "Content (cat -v):"
assert_contains "--show prints script body" "$CAP_OUT" "set -Eeuo pipefail"
assert_contains "--show prints script shebang" "$CAP_OUT" "#!/usr/bin/env bash"
show_content_line=$(line_number_containing "$CAP_OUT" "Content (cat -v):")
show_dry_line=$(line_number_containing "$CAP_OUT" "Dry run: not running.")
if [ "$show_content_line" -gt 0 ] && [ "$show_content_line" -lt "$show_dry_line" ]; then
  ok "--show prints content before dry-run output"
else
  fail "--show prints content before dry-run output" "content=$show_content_line dry=$show_dry_line"
fi

root="$TMPROOT/noshebangroot"
task="20200101T000100Z_noshebang"
mkdir -p "$root/$task"
chmod 700 "$root/$task"
noshebang_script="$root/$task/${task}_apply.sh"
cat > "$noshebang_script" <<'EOF'
# No shebang fixture.
set -Eeuo pipefail
printf 'OK: no shebang\n' > "$STAGED_LOG"
printf 'NOSHEBANG\n'
EOF
chmod 700 "$noshebang_script"

run_cmd env STAGED_ROOT="$root" STAGED_YES=1 STAGED_SHARED=0 bash "$STAGED" apply noshebang
assert_status "script without shebang runs via bash" 0 "$CAP_STATUS"
assert_contains "script without shebang produces output" "$CAP_OUT" "NOSHEBANG"
assert_file_exists "script without shebang creates log" "$root/$task/${task}_apply.log"

# ------------------------------------------- approval screen layout -------

root="$TMPROOT/screenroot"
task="20200101T000100Z_server_cross-user-setup"
dir="$root/$task"
mkdir -p "$dir"
chmod 700 "$dir"
screen_script="$dir/${task}_apply.sh"
cat > "$screen_script" <<'EOF'
#!/usr/bin/env bash
# This is a long leading description that should wrap across several lines
# and include every comment line through the final sentence.
set -Eeuo pipefail
printf 'OK: screen fixture\n' > "$STAGED_LOG"
EOF
chmod 700 "$screen_script"
touch -t 202001010001.00 "$screen_script"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 COLUMNS=40 bash "$STAGED" apply setup -n
assert_status "wrapped description dry-run exits 0" 0 "$CAP_STATUS"
assert_contains "title turns dashes and underscores into spaces" "$CAP_OUT" "· server cross user setup"
assert_contains "wrapped description first line" "$CAP_OUT" "  This is a long leading description"
assert_contains "wrapped description full leading comment" "$CAP_OUT" "  the final sentence."
assert_not_contains "wrapped description does not keep unwrapped source line" "$CAP_OUT" \
  "This is a long leading description that should wrap across several lines"

# Revert title says so and keeps the readable description.
cat > "$dir/${task}_revert.sh" <<'EOF'
#!/usr/bin/env bash
# Reverts the screen fixture.
set -Eeuo pipefail
printf 'OK: revert fixture\n' > "$STAGED_LOG"
EOF
chmod 700 "$dir/${task}_revert.sh"
touch -t 202001010001.00 "$dir/${task}_revert.sh"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 COLUMNS=80 bash "$STAGED" revert setup -n
assert_status "revert dry-run with readable title exits 0" 0 "$CAP_STATUS"
assert_contains "revert title says revert" "$CAP_OUT" "· revert · server cross user setup"

# Applied warning appears only when applied, with local day/time.
root="$TMPROOT/appliedroot"
task="20200101T000100Z_already-there"
dir="$root/$task"
mkdir -p "$dir"
chmod 700 "$dir"
applied_script="$dir/${task}_apply.sh"
cat > "$applied_script" <<'EOF'
#!/usr/bin/env bash
# Applied fixture.
set -Eeuo pipefail
printf 'OK: applied\n' > "$STAGED_LOG"
EOF
chmod 700 "$applied_script"
touch -t 202001010001.00 "$applied_script"
applied_log="$dir/${task}_apply.log"
printf 'OK: previous run\n' > "$applied_log"
touch -t 202001010002.30 "$applied_log"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 COLUMNS=80 bash "$STAGED" apply already -n
assert_status "applied dry-run exits 0" 0 "$CAP_STATUS"
assert_contains "applied screen shows one warning with local time" "$CAP_OUT" \
  "  ⚠ Already applied Wed 2020-01-01 00:02. Enter runs it again."

# Age labels and color thresholds. Helper sets mtime from epoch portably.
touch_epoch() {
  local f=$1 t=$2 stamp=''
  if stamp=$(date -d "@$t" '+%Y%m%d%H%M.%S' 2>/dev/null) || \
     stamp=$(date -r "$t" '+%Y%m%d%H%M.%S' 2>/dev/null); then
    touch -t "$stamp" "$f"
    return $?
  fi
  return 1
}

root="$TMPROOT/ageroot"
now_epoch=$(date +%s)
make_age_task() {
  local name=$1 epoch=$2 d="$root/$1"
  mkdir -p "$d"
  chmod 700 "$d"
  cat > "$d/${name}_apply.sh" <<'EOF'
#!/usr/bin/env bash
# Age fixture.
set -Eeuo pipefail
EOF
  chmod 700 "$d/${name}_apply.sh"
  touch_epoch "$d/${name}_apply.sh" "$epoch" || exit 1
}
make_age_task "20200101T000100Z_hours-old" "$((now_epoch - 7200))"
make_age_task "20200101T000200Z_days-old" "$((now_epoch - 172800))"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 COLUMNS=80 bash "$STAGED" apply hours-old -n
assert_status "hours-old dry-run exits 0" 0 "$CAP_STATUS"
assert_contains "age shows hours" "$CAP_OUT" "2 hours ago"

run_cmd env STAGED_ROOT="$root" STAGED_YES=0 COLUMNS=80 bash "$STAGED" apply days-old -n
assert_status "days-old dry-run exits 0" 0 "$CAP_STATUS"
assert_contains "age shows days" "$CAP_OUT" "2 days ago"

# Interactive pty checks when script(1) is available (Linux util-linux or BSD).
pty_style=''
if command -v script >/dev/null 2>&1; then
  if script -qec true /dev/null >/dev/null 2>&1; then
    pty_style=linux
  elif script -q /dev/null true >/dev/null 2>&1; then
    pty_style=bsd
  fi
fi
run_pty() {
  local keys=$1 wrapper=$2
  # Keep the pipe open briefly: BSD script(1) turns an immediate EOF into ^D
  # on the pty, which would race the first read.
  if [ "$pty_style" = linux ]; then
    { printf '%s' "$keys"; sleep 1; } | script -qec "$wrapper" /dev/null
  elif [ "$pty_style" = bsd ]; then
    { printf '%s' "$keys"; sleep 1; } | script -q /dev/null "$wrapper"
  else
    return 127
  fi
}

if [ -n "$pty_style" ]; then
  esc=$(printf '\033')
  wrapper="$TMPROOT/pty-wrapper.sh"
  make_wrapper() {
    local body=$1
    cat > "$wrapper" <<EOF
#!/bin/sh
exec env $body
EOF
    chmod 700 "$wrapper"
  }

  make_wrapper "STAGED_ROOT='$root' COLUMNS=80 bash '$STAGED' apply hours-old -n"
  CAP_OUT=$(run_pty '' "$wrapper" 2>&1)
  CAP_STATUS=$?
  assert_status "pty dry-run exits 0" 0 "$CAP_STATUS"
  assert_contains "pty yellow age has yellow color" "$CAP_OUT" "${esc}[33m2 hours ago${esc}[0m"

  make_wrapper "STAGED_ROOT='$root' COLUMNS=80 bash '$STAGED' apply days-old -n"
  CAP_OUT=$(run_pty '' "$wrapper" 2>&1)
  CAP_STATUS=$?
  assert_status "pty old dry-run exits 0" 0 "$CAP_STATUS"
  assert_contains "pty red age has red color" "$CAP_OUT" "${esc}[31m2 days ago${esc}[0m"

  make_wrapper "STAGED_ROOT='$root' COLUMNS=80 NO_COLOR=1 bash '$STAGED' apply hours-old -n"
  CAP_OUT=$(run_pty '' "$wrapper" 2>&1)
  CAP_STATUS=$?
  assert_status "pty NO_COLOR dry-run exits 0" 0 "$CAP_STATUS"
  assert_not_contains "NO_COLOR disables color on tty" "$CAP_OUT" "$esc"

  make_age_task "20200101T000300Z_fresh-now" "$(date +%s)"
  make_wrapper "STAGED_ROOT='$root' COLUMNS=80 bash '$STAGED' apply fresh-now -n"
  CAP_OUT=$(run_pty '' "$wrapper" 2>&1)
  CAP_STATUS=$?
  assert_status "pty fresh dry-run exits 0" 0 "$CAP_STATUS"
  assert_contains "fresh age is green on tty" "$CAP_OUT" "${esc}[32mjust now${esc}[0m"

  # Enter runs, d shows details and prompts again, any other key aborts.
  root="$TMPROOT/ptyroot"
  task="20200101T000100Z_keyboard-task"
  dir="$root/$task"
  mkdir -p "$dir"
  chmod 700 "$dir"
  cat > "$dir/${task}_apply.sh" <<'EOF'
#!/usr/bin/env bash
# Keyboard fixture.
set -Eeuo pipefail
printf 'OK: keyboard\n' > "$STAGED_LOG"
EOF
  chmod 700 "$dir/${task}_apply.sh"
  pty_log="$dir/${task}_apply.log"

  make_wrapper "STAGED_ROOT='$root' COLUMNS=80 bash '$STAGED' apply keyboard"
  CAP_OUT=$(run_pty $'d\n\n' "$wrapper" 2>&1)
  CAP_STATUS=$?
  assert_status "d then Enter exits 0" 0 "$CAP_STATUS"
  assert_contains "d prints task dir details" "$CAP_OUT" "Task dir: $dir"
  assert_contains "d prints script details" "$CAP_OUT" "Script:   $dir/${task}_apply.sh"
  assert_contains "d prints log details" "$CAP_OUT" "Log:      $pty_log"
  assert_contains "d prints SHA256 details" "$CAP_OUT" "SHA256:   "
  assert_contains "d prompts again" "$CAP_OUT" "Enter run · d details · any other key aborts"
  assert_file_exists "d then Enter runs script" "$pty_log"
  rm -f "$pty_log"

  CAP_OUT=$(run_pty 'x' "$wrapper" 2>&1)
  CAP_STATUS=$?
  if [ "$CAP_STATUS" -ne 0 ]; then
    ok "any other key aborts"
  else
    fail "any other key aborts" "exit status was 0"
  fi
  assert_contains "abort message is clear" "$CAP_OUT" "Aborted."
  assert_file_absent "abort does not run script" "$pty_log"

  CAP_OUT=$(run_pty $'\n' "$wrapper" 2>&1)
  CAP_STATUS=$?
  assert_status "Enter runs script" 0 "$CAP_STATUS"
  assert_file_exists "Enter creates log" "$pty_log"
else
  ok "pty interactive tests skipped (script not usable)"
fi

printf '\n%d passed, %d failed\n' "$pass_count" "$fail_count"
if [ "$fail_count" -ne 0 ]; then
  exit 1
fi
exit 0
