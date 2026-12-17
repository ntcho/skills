#!/usr/bin/env bash
# Tests for scripts/install.sh. Bash 3.2 compatible; zsh is optional.
set -u

test_dir=$(cd "$(dirname -- "$0")" && pwd)
skill_dir=$(cd "$test_dir/.." && pwd)
INSTALLER="$skill_dir/scripts/install.sh"
STAGED_SRC="$skill_dir/scripts/staged"

TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/privshell-install-test.XXXXXX") || exit 1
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
  local desc=$1 expected=$2 actual=$3
  if [ "$actual" -eq "$expected" ]; then
    ok "$desc"
  else
    fail "$desc" "expected exit $expected, got $actual"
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
    fail "$desc" "path should not exist: $path"
  fi
}

assert_dir_exists() {
  local desc=$1 path=$2
  if [ -d "$path" ]; then
    ok "$desc"
  else
    fail "$desc" "directory not found: $path"
  fi
}

assert_symlink() {
  local desc=$1 path=$2
  if [ -L "$path" ]; then
    ok "$desc"
  else
    fail "$desc" "not a symlink: $path"
  fi
}

assert_executable() {
  local desc=$1 path=$2
  if [ -x "$path" ]; then
    ok "$desc"
  else
    fail "$desc" "not executable: $path"
  fi
}

assert_same_file() {
  local desc=$1 a=$2 b=$3
  if cmp -s "$a" "$b"; then
    ok "$desc"
  else
    fail "$desc" "files differ: $a and $b"
  fi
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

file_mode() {
  local m=''
  m=$(stat -c %a "$1" 2>/dev/null) || m=$(stat -f %Lp "$1" 2>/dev/null) || m=''
  printf '%s\n' "$m"
}

file_inode() {
  local i=''
  i=$(stat -c %i "$1" 2>/dev/null) || i=$(stat -f %i "$1" 2>/dev/null) || i=''
  printf '%s\n' "$i"
}

count_prefix() {
  local dir=$1 prefix=$2 f n=0
  for f in "$dir/$prefix"*; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      n=$((n + 1))
    fi
  done
  printf '%s\n' "$n"
}

first_prefix_file() {
  local dir=$1 prefix=$2 f
  for f in "$dir/$prefix"*; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      printf '%s\n' "$f"
      return 0
    fi
  done
  return 1
}

count_line_exact() {
  local f=$1 needle=$2 line n=0
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "$needle" ]; then
      n=$((n + 1))
    fi
  done < "$f"
  printf '%s\n' "$n"
}

new_home() {
  local h="$TMPROOT/$1"
  mkdir -p "$h"
  printf '%s\n' "$h"
}

CAP_OUT=''
CAP_STATUS=0
TEST_XDG_STATE_HOME=''
run_inst() {
  local home_dir=$1 shell_path=$2
  shift 2
  CAP_OUT=$(env HOME="$home_dir" SHELL="$shell_path" XDG_STATE_HOME="${TEST_XDG_STATE_HOME-}" bash "$INSTALLER" "$@" 2>&1)
  CAP_STATUS=$?
}

# ------------------------------------------------ zsh install + idempotency --

home=$(new_home zsh-install)
printf '# existing zshrc\nexport EXISTING=1\n' > "$home/.zshrc"
chmod 640 "$home/.zshrc"
old_content=$(cat "$home/.zshrc")

run_inst "$home" /bin/zsh --dry-run
assert_status "install dry-run exits 0" 0 "$CAP_STATUS"
assert_contains "install dry-run prints planned actions" "$CAP_OUT" "Would"
assert_eq "install dry-run leaves rc unchanged" "$(cat "$home/.zshrc")" "$old_content"
assert_eq "install dry-run creates no rc backup" "$(count_prefix "$home" ".zshrc.bak-")" "0"
assert_file_absent "install dry-run creates no runner" "$home/.local/bin/staged"
assert_file_absent "install dry-run creates no task root" "$home/.local/state/privileged-shell/tasks"

run_inst "$home" /bin/zsh
assert_status "zsh install exits 0" 0 "$CAP_STATUS"
content=$(cat "$home/.zshrc")
assert_contains "zsh rc has marked block start" "$content" "# >>> privileged-shell >>>"
assert_contains "zsh rc has marked block end" "$content" "# <<< privileged-shell <<<"
assert_contains "zsh rc has helper comment" "$content" "Privileged Shell Workflow helpers"
assert_contains "zsh rc has PATH export" "$content" 'export PATH="$HOME/.local/bin:$PATH"'
assert_contains "zsh rc has sapp" "$content" 'sapp() { command staged apply "$@"; }'
assert_contains "zsh rc has srev" "$content" 'srev() { command staged revert "$@"; }'
assert_contains "zsh rc has slist" "$content" 'slist() { command staged list "$@"; }'
assert_contains "zsh rc preserves existing line" "$content" "export EXISTING=1"
assert_eq "zsh rc has one block start" "$(count_line_exact "$home/.zshrc" "# >>> privileged-shell >>>")" "1"
assert_eq "zsh rc has one block end" "$(count_line_exact "$home/.zshrc" "# <<< privileged-shell <<<")" "1"
assert_eq "zsh rc preserves permissions" "$(file_mode "$home/.zshrc")" "640"
assert_eq "zsh install creates one rc backup" "$(count_prefix "$home" ".zshrc.bak-")" "1"
backup=$(first_prefix_file "$home" ".zshrc.bak-")
assert_file_exists "zsh rc backup exists" "$backup"
assert_eq "zsh rc backup has old content" "$(cat "$backup")" "$old_content"
assert_file_exists "installed runner exists" "$home/.local/bin/staged"
assert_executable "installed runner is executable" "$home/.local/bin/staged"
assert_same_file "installed runner matches source" "$STAGED_SRC" "$home/.local/bin/staged"
assert_eq "installed runner mode is 755" "$(file_mode "$home/.local/bin/staged")" "755"
assert_dir_exists "default task root created" "$home/.local/state/privileged-shell/tasks"
assert_eq "default task root mode is 700" "$(file_mode "$home/.local/state/privileged-shell/tasks")" "700"
bash -n "$home/.local/bin/staged"
assert_status "installed runner passes bash -n" 0 "$?"
if command -v zsh >/dev/null 2>&1; then
  zsh -n "$home/.zshrc"
  assert_status "zsh rc passes zsh -n" 0 "$?"
else
  ok "zsh rc syntax check skipped (zsh not available)"
fi

run_inst "$home" /bin/zsh
assert_status "second zsh install exits 0" 0 "$CAP_STATUS"
assert_contains "second install reports up to date" "$CAP_OUT" "up to date"
assert_eq "second install keeps one block" "$(count_line_exact "$home/.zshrc" "# >>> privileged-shell >>>")" "1"
assert_eq "second install leaves rc unchanged" "$(cat "$home/.zshrc")" "$content"
assert_eq "second install creates no new rc backup" "$(count_prefix "$home" ".zshrc.bak-")" "1"
assert_eq "second install creates no staged backup" "$(count_prefix "$home/.local/bin" "staged.bak-")" "0"

# ----------------------------------------------------------- symlink rc -----

home=$(new_home symlink)
mkdir -p "$home/dotfiles"
target="$home/dotfiles/zshrc"
printf '# symlink original\nexport SYM=1\n' > "$target"
chmod 600 "$target"
old_symlink_content=$(cat "$target")
inode_before=$(file_inode "$target")
ln -s "$target" "$home/.zshrc"

run_inst "$home" /bin/zsh
assert_status "symlink rc install exits 0" 0 "$CAP_STATUS"
assert_symlink "rc remains a symlink" "$home/.zshrc"
assert_eq "rc symlink target inode is preserved" "$(file_inode "$target")" "$inode_before"
assert_eq "rc target mode is preserved" "$(file_mode "$target")" "600"
target_content=$(cat "$target")
assert_contains "symlink target receives managed block" "$target_content" "# >>> privileged-shell >>>"
assert_contains "symlink target preserves original line" "$target_content" "export SYM=1"
assert_eq "symlink rc backup count" "$(count_prefix "$home" ".zshrc.bak-")" "1"
backup=$(first_prefix_file "$home" ".zshrc.bak-")
if [ -f "$backup" ] && [ ! -L "$backup" ]; then
  ok "symlink rc backup is a regular file"
else
  fail "symlink rc backup is a regular file" "$backup"
fi
assert_eq "symlink rc backup contains old content" "$(cat "$backup")" "$old_symlink_content"
assert_eq "symlink rc backup preserves mode" "$(file_mode "$backup")" "600"

# ------------------------------------------- bash shell + legacy migration ---

home=$(new_home legacy)
cat > "$home/.bashrc" <<'EOF'
# keep before
export BEFORE=1
# --- staged / Privileged Shell Workflow helpers ---
export PATH="$HOME/.local/bin:$PATH"
# legacy comment one
# legacy comment two
sapp() { command staged apply "$@"; }
srev() { command staged revert "$@"; }
slist() { command staged list "$@"; }
# keep after
export AFTER=1
EOF
old_legacy_content=$(cat "$home/.bashrc")

run_inst "$home" /bin/bash
assert_status "legacy install exits 0" 0 "$CAP_STATUS"
content=$(cat "$home/.bashrc")
assert_contains "bash shell updates .bashrc" "$content" "# >>> privileged-shell >>>"
assert_file_absent "bash shell does not create .zshrc" "$home/.zshrc"
assert_contains "legacy migration preserves line before" "$content" "export BEFORE=1"
assert_contains "legacy migration preserves line after" "$content" "export AFTER=1"
assert_not_contains "legacy migration removes legacy header" "$content" "# --- staged / Privileged Shell Workflow helpers ---"
assert_not_contains "legacy migration removes legacy comment one" "$content" "# legacy comment one"
assert_not_contains "legacy migration removes legacy comment two" "$content" "# legacy comment two"
assert_contains "legacy migration writes new sapp" "$content" 'sapp() { command staged apply "$@"; }'
assert_eq "legacy migration has one marked block" "$(count_line_exact "$home/.bashrc" "# >>> privileged-shell >>>")" "1"
before_line=$(line_number_containing "$content" "export BEFORE=1")
after_line=$(line_number_containing "$content" "export AFTER=1")
block_line=$(line_number_containing "$content" "# >>> privileged-shell >>>")
if [ "$before_line" -lt "$after_line" ] && [ "$after_line" -lt "$block_line" ]; then
  ok "legacy migration preserves line order and appends block"
else
  fail "legacy migration preserves line order and appends block" \
    "before=$before_line after=$after_line block=$block_line"
fi
assert_eq "legacy migration creates rc backup" "$(count_prefix "$home" ".bashrc.bak-")" "1"
backup=$(first_prefix_file "$home" ".bashrc.bak-")
assert_eq "legacy rc backup has old content" "$(cat "$backup")" "$old_legacy_content"
bash -n "$home/.bashrc"
assert_status "migrated bashrc passes bash -n" 0 "$?"

home=$(new_home legacy-unclosed)
cat > "$home/.bashrc" <<'EOF'
# keep me
export KEEP=1
# --- staged / Privileged Shell Workflow helpers ---
export PATH="$HOME/.local/bin:$PATH"
# legacy comment one
EOF
cp "$home/.bashrc" "$TMPROOT/legacy-unclosed.snapshot"
run_inst "$home" /bin/bash
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "unclosed legacy block fails install"
else
  fail "unclosed legacy block fails install" "exit status was 0"
fi
assert_contains "unclosed legacy error is clear" "$CAP_OUT" "not closed"
assert_same_file "unclosed legacy leaves rc unchanged" "$TMPROOT/legacy-unclosed.snapshot" "$home/.bashrc"
assert_eq "unclosed legacy creates no backup" "$(count_prefix "$home" ".bashrc.bak-")" "0"
assert_file_absent "unclosed legacy creates no runner" "$home/.local/bin/staged"
assert_file_absent "unclosed legacy creates no task root" "$home/.local/state/privileged-shell/tasks"
if [ ! -e "$home/.local" ]; then
  ok "unclosed legacy makes no changes at all"
else
  fail "unclosed legacy makes no changes at all" "$home/.local exists"
fi

# ------------------------------------------- --root / --shared / --bin / --rc

home=$(new_home options)
root_arg="$TMPROOT/task root's"
custom_bin="$home/custom bin"
custom_rc="$home/customrc"

run_inst "$home" /bin/zsh --root "$root_arg" --shared --bin "$custom_bin" --rc "$custom_rc"
assert_status "custom options install exits 0" 0 "$CAP_STATUS"
assert_file_exists "custom rc created" "$custom_rc"
content=$(cat "$custom_rc")
assert_contains "custom rc has shared flag" "$content" "export STAGED_SHARED=1"
expected_root_line="export STAGED_ROOT='${TMPROOT}/task root'\\''s'"
assert_contains "custom root line is single-quote escaped" "$content" "$expected_root_line"
assert_contains "custom rc PATH uses actual bin" "$content" "export PATH='${custom_bin}':\"\$PATH\""
assert_contains "custom rc has marked block" "$content" "# >>> privileged-shell >>>"
assert_file_exists "custom bin runner installed" "$custom_bin/staged"
assert_executable "custom bin runner executable" "$custom_bin/staged"
bash_path=$(command -v bash)
found_staged=$(PATH=/usr/bin:/bin "$bash_path" -c '. "$1" >/dev/null 2>&1; command -v staged' _ "$custom_rc")
assert_eq "custom rc PATH finds installed runner" "$found_staged" "$custom_bin/staged"
assert_file_absent "custom --root directory is not created" "$root_arg"
assert_file_absent "custom rc leaves default zshrc absent" "$home/.zshrc"
assert_file_absent "custom --root skips default task root" "$home/.local/state/privileged-shell/tasks"
bash -n "$custom_rc"
assert_status "custom rc passes bash -n" 0 "$?"

# --------------------------------------------- relative --root rejection -----

home=$(new_home relative-root)
printf '# keep rc\nexport KEEP=1\n' > "$home/.bashrc"
cp "$home/.bashrc" "$TMPROOT/relative-root.snapshot"

run_inst "$home" /bin/bash --root relative/tasks
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "relative --root is rejected"
else
  fail "relative --root is rejected" "exit status was 0"
fi
assert_contains "relative --root error is clear" "$CAP_OUT" "absolute"
assert_same_file "relative --root leaves rc unchanged" "$TMPROOT/relative-root.snapshot" "$home/.bashrc"
assert_file_absent "relative --root creates no runner" "$home/.local/bin/staged"
assert_file_absent "relative --root creates no task root" "$home/.local/state/privileged-shell/tasks"
assert_eq "relative --root creates no rc backup" "$(count_prefix "$home" ".bashrc.bak-")" "0"
if [ ! -e "$home/.local" ]; then
  ok "relative --root makes no changes at all"
else
  fail "relative --root makes no changes at all" "$home/.local exists"
fi

run_inst "$home" /bin/bash --root=relative/tasks2
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "relative --root= is rejected"
else
  fail "relative --root= is rejected" "exit status was 0"
fi
assert_contains "relative --root= error is clear" "$CAP_OUT" "absolute"
assert_same_file "relative --root= leaves rc unchanged" "$TMPROOT/relative-root.snapshot" "$home/.bashrc"
assert_file_absent "relative --root= creates no runner" "$home/.local/bin/staged"

# ------------------------------------------------ XDG_STATE_HOME root --------

home=$(new_home xdg-root)
TEST_XDG_STATE_HOME="$TMPROOT/xdg-state"
run_inst "$home" /bin/bash
TEST_XDG_STATE_HOME=''
assert_status "install with XDG_STATE_HOME exits 0" 0 "$CAP_STATUS"
assert_dir_exists "XDG default task root created" "$TMPROOT/xdg-state/privileged-shell/tasks"
assert_eq "XDG default task root mode is 700" "$(file_mode "$TMPROOT/xdg-state/privileged-shell/tasks")" "700"
assert_file_absent "XDG default root is not under HOME" "$home/.local/state/privileged-shell/tasks"

# ------------------------------------------------ existing runner backup -----

home=$(new_home runner-backup)
mkdir -p "$home/.local/bin"
printf '#!/usr/bin/env bash\necho old runner\n' > "$home/.local/bin/staged"
chmod 700 "$home/.local/bin/staged"
old_runner_content=$(cat "$home/.local/bin/staged")
old_runner_mode=$(file_mode "$home/.local/bin/staged")

run_inst "$home" /bin/bash
assert_status "install over existing runner exits 0" 0 "$CAP_STATUS"
assert_same_file "new runner replaces old content" "$STAGED_SRC" "$home/.local/bin/staged"
assert_executable "new runner executable" "$home/.local/bin/staged"
assert_eq "new runner mode is 755" "$(file_mode "$home/.local/bin/staged")" "755"
assert_eq "old runner backed up once" "$(count_prefix "$home/.local/bin" "staged.bak-")" "1"
runner_backup=$(first_prefix_file "$home/.local/bin" "staged.bak-")
assert_eq "runner backup preserves content" "$(cat "$runner_backup")" "$old_runner_content"
assert_eq "runner backup preserves mode" "$(file_mode "$runner_backup")" "$old_runner_mode"

# --------------------------------------------------------------- uninstall --

home=$(new_home uninstall)
printf '# user line one\nexport USER=1\n' > "$home/.bashrc"
chmod 640 "$home/.bashrc"
run_inst "$home" /bin/bash
assert_status "uninstall setup install exits 0" 0 "$CAP_STATUS"
# Add a legacy line after install; uninstall must leave legacy lines alone.
printf '# --- staged / Privileged Shell Workflow legacy ---\n' >> "$home/.bashrc"
rc_before_uninstall=$(cat "$home/.bashrc")
backups_before=$(count_prefix "$home" ".bashrc.bak-")

run_inst "$home" /bin/bash --uninstall --dry-run
assert_status "uninstall dry-run exits 0" 0 "$CAP_STATUS"
assert_contains "uninstall dry-run prints planned actions" "$CAP_OUT" "Would"
assert_eq "uninstall dry-run leaves rc unchanged" "$(cat "$home/.bashrc")" "$rc_before_uninstall"
assert_eq "uninstall dry-run creates no backup" "$(count_prefix "$home" ".bashrc.bak-")" "$backups_before"
assert_file_exists "uninstall dry-run leaves runner" "$home/.local/bin/staged"

run_inst "$home" /bin/bash --uninstall
assert_status "uninstall exits 0" 0 "$CAP_STATUS"
rc_after=$(cat "$home/.bashrc")
assert_contains "uninstall preserves user line" "$rc_after" "export USER=1"
assert_contains "uninstall preserves legacy line" "$rc_after" "# --- staged / Privileged Shell Workflow legacy ---"
assert_not_contains "uninstall removes block start" "$rc_after" "# >>> privileged-shell >>>"
assert_not_contains "uninstall removes block end" "$rc_after" "# <<< privileged-shell <<<"
assert_not_contains "uninstall removes helper function" "$rc_after" 'sapp() { command staged apply "$@"; }'
assert_not_contains "uninstall removes managed PATH line" "$rc_after" 'export PATH="$HOME/.local/bin:$PATH"'
assert_eq "uninstall preserves rc mode" "$(file_mode "$home/.bashrc")" "640"
assert_eq "uninstall creates rc backup" "$(count_prefix "$home" ".bashrc.bak-")" "$((backups_before + 1))"
found_block_backup=0
for f in "$home/.bashrc.bak-"*; do
  if [ -f "$f" ] && grep -q '^# >>> privileged-shell >>>$' "$f"; then
    found_block_backup=1
  fi
done
assert_eq "uninstall backup contains previous block" "$found_block_backup" "1"
assert_file_absent "uninstall removes installed runner" "$home/.local/bin/staged"
assert_dir_exists "uninstall leaves default task root" "$home/.local/state/privileged-shell/tasks"

rc_after_first_uninstall=$(cat "$home/.bashrc")
backups_after_first=$(count_prefix "$home" ".bashrc.bak-")
run_inst "$home" /bin/bash --uninstall
assert_status "second uninstall exits 0 when already absent" 0 "$CAP_STATUS"
assert_eq "second uninstall leaves rc unchanged" "$(cat "$home/.bashrc")" "$rc_after_first_uninstall"
assert_eq "second uninstall creates no backup" "$(count_prefix "$home" ".bashrc.bak-")" "$backups_after_first"

# ----------------------------------------------------------- bad shell ------

home=$(new_home badshell)
run_inst "$home" /bin/fish
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "unknown SHELL fails"
else
  fail "unknown SHELL fails" "exit status was 0"
fi
assert_contains "unknown SHELL error is clear" "$CAP_OUT" "unsupported shell"
assert_file_absent "unknown SHELL creates no runner" "$home/.local/bin/staged"

run_inst "$home" /bin/bash --shell fish
if [ "$CAP_STATUS" -ne 0 ]; then
  ok "--shell with unknown value fails"
else
  fail "--shell with unknown value fails" "exit status was 0"
fi
assert_file_absent "bad --shell creates no bashrc" "$home/.bashrc"

printf '\n%d passed, %d failed\n' "$pass_count" "$fail_count"
if [ "$fail_count" -ne 0 ]; then
  exit 1
fi
exit 0
