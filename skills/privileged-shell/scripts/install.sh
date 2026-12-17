#!/usr/bin/env bash
# install.sh -- install the staged runner and shell helpers for the
# Privileged Shell Workflow skill.
#
# Usage:
#   ./install.sh [options]
#
# Options:
#   --shell bash|zsh   shell rc to update (default: basename of $SHELL)
#   --rc FILE          override the shell rc file path
#   --bin DIR          install runner here (default: $HOME/.local/bin)
#   --root DIR         write export STAGED_ROOT='DIR' in the managed block
#   --shared           write export STAGED_SHARED=1 in the managed block
#   --uninstall        remove the managed block and the installed runner
#   --dry-run          print planned actions without writing anything
#   -h, --help         this text
set -Eeuo pipefail

prog=install.sh
tmp=''
cleanup() {
  if [ -n "${tmp:-}" ] && [ -e "$tmp" ]; then
    rm -f "$tmp"
  fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

die() {
  printf '%s: %s\n' "$prog" "$1" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage:
  install.sh [options]

Install the `staged` approval runner next to this script into ~/.local/bin and
add a managed helper block (sapp, srev, slist) to your shell rc file.

Options:
  --shell bash|zsh   shell rc to update (default: basename of $SHELL)
  --rc FILE          override the rc file path
  --bin DIR          directory for the staged runner (default: $HOME/.local/bin)
  --root DIR         write export STAGED_ROOT='DIR' in the managed block;
                     DIR must be absolute; do not create DIR
  --shared           write export STAGED_SHARED=1 in the managed block
                     (child scripts use umask 027)
  --uninstall        remove the managed block and the installed staged runner
  --dry-run          print planned actions without writing anything
  -h, --help         this text

With no --root, the default task directory
${XDG_STATE_HOME:-$HOME/.local/state}/privileged-shell/tasks is created
with mode 700.

The installer is idempotent: re-running replaces only the marked block between
# >>> privileged-shell >>> and # <<< privileged-shell <<<, backs up a changed
rc file, and leaves rc file symlinks and permissions intact. A legacy unmarked
# --- staged / Privileged Shell Workflow ... block is migrated to the marked
block. --uninstall leaves task directories, backups, and legacy lines alone.
EOF
}

shell_opt=''
rc_opt=''
bin_opt=''
opt_root=''
opt_root_set=0
opt_shared=0
uninstall=0
dry_run=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --shell)
      [ "$#" -ge 2 ] || die '--shell requires a value (bash or zsh)'
      shell_opt=$2
      shift
      ;;
    --shell=*) shell_opt=${1#--shell=} ;;
    --rc)
      [ "$#" -ge 2 ] || die '--rc requires a file path'
      rc_opt=$2
      shift
      ;;
    --rc=*) rc_opt=${1#--rc=} ;;
    --bin)
      [ "$#" -ge 2 ] || die '--bin requires a directory'
      bin_opt=$2
      shift
      ;;
    --bin=*) bin_opt=${1#--bin=} ;;
    --root)
      [ "$#" -ge 2 ] || die '--root requires a directory'
      opt_root=$2
      opt_root_set=1
      shift
      ;;
    --root=*)
      opt_root=${1#--root=}
      opt_root_set=1
      ;;
    --shared) opt_shared=1 ;;
    --uninstall) uninstall=1 ;;
    --dry-run) dry_run=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

[ -n "${HOME:-}" ] || die 'HOME is not set'

if [ -n "$shell_opt" ]; then
  shell=$shell_opt
else
  shell_path=${SHELL:-}
  if [ -z "$shell_path" ]; then
    die 'SHELL is not set; pass --shell bash or --shell zsh'
  fi
  shell=${shell_path##*/}
fi
case "$shell" in
  bash|zsh) ;;
  *) die "unsupported shell: $shell (use --shell bash or --shell zsh)" ;;
esac

if [ -n "$rc_opt" ]; then
  rc=$rc_opt
else
  rc="$HOME/.${shell}rc"
fi
[ -n "$rc" ] || die 'rc path is empty'

if [ -n "$bin_opt" ]; then
  bin=$bin_opt
else
  bin="$HOME/.local/bin"
fi
[ -n "$bin" ] || die 'bin directory is empty'

if [ "$opt_root_set" -eq 1 ]; then
  [ -n "$opt_root" ] || die '--root requires a non-empty directory'
  case "$opt_root" in
    /*) ;;
    *) die "--root must be an absolute path: $opt_root" ;;
  esac
fi

script_dir=$(cd "$(dirname -- "$0")" && pwd)
src="$script_dir/staged"

run_stamp=$(date -u '+%Y%m%dT%H%M%SZ') || die 'cannot format UTC timestamp'

# --------------------------------------------------------------- rc helpers --

shell_single_quote() {
  local s=$1 out="'" rest
  rest=$s
  while :; do
    case "$rest" in
      *"'"*)
        out="${out}${rest%%\'*}'\\''"
        rest=${rest#*\'}
        ;;
      *)
        out="${out}${rest}'"
        break
        ;;
    esac
  done
  printf '%s\n' "$out"
}

is_legacy_start() {
  case "$1" in
    '# --- staged / Privileged Shell Workflow '*---) return 0 ;;
    *) return 1 ;;
  esac
}

is_legacy_end() {
  case "$1" in
    slist'()'[[:space:]]*'{'*'command staged list'*'}') return 0 ;;
    *) return 1 ;;
  esac
}

emit_block() {
  local quoted quoted_bin
  printf '%s\n' '# >>> privileged-shell >>>'
  printf '%s\n' '# Privileged Shell Workflow helpers; managed by install.sh (replaced on reinstall).'
  if [ "$bin" = "$HOME/.local/bin" ]; then
    printf '%s\n' 'export PATH="$HOME/.local/bin:$PATH"'
  else
    quoted_bin=$(shell_single_quote "$bin")
    printf 'export PATH=%s:"$PATH"\n' "$quoted_bin"
  fi
  if [ "$opt_root_set" -eq 1 ]; then
    quoted=$(shell_single_quote "$opt_root")
    printf 'export STAGED_ROOT=%s\n' "$quoted"
  fi
  if [ "$opt_shared" -eq 1 ]; then
    printf '%s\n' 'export STAGED_SHARED=1'
  fi
  printf '%s\n' 'sapp() { command staged apply "$@"; }'
  printf '%s\n' 'srev() { command staged revert "$@"; }'
  printf '%s\n' 'slist() { command staged list "$@"; }'
  printf '%s\n' '# <<< privileged-shell <<<'
}

# Reject an unclosed legacy or marked block before anything is changed.
validate_rc_install() {
  local src_file=$1 line in_legacy=0 in_marked=0
  if [ ! -e "$src_file" ]; then return 0; fi
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$in_legacy" -eq 1 ]; then
      if is_legacy_end "$line"; then in_legacy=0; fi
      continue
    fi
    if [ "$in_marked" -eq 1 ]; then
      if [ "$line" = '# <<< privileged-shell <<<' ]; then in_marked=0; fi
      continue
    fi
    if is_legacy_start "$line"; then
      in_legacy=1
      continue
    fi
    if [ "$line" = '# >>> privileged-shell >>>' ]; then
      in_marked=1
      continue
    fi
  done < "$src_file"
  if [ "$in_legacy" -eq 1 ]; then
    printf '%s: legacy privileged-shell block is not closed in %s; no changes made\n' "$prog" "$src_file" >&2
    return 1
  fi
  if [ "$in_marked" -eq 1 ]; then
    printf '%s: privileged-shell block is not closed in %s; no changes made\n' "$prog" "$src_file" >&2
    return 1
  fi
  return 0
}

# Print new rc content: the managed block replaces the first existing marked
# block (or is appended), and legacy unmarked blocks are removed.
transform_install_rc() {
  local src_file=$1 line in_legacy=0 in_marked=0 emitted=0
  if [ -e "$src_file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      if [ "$in_legacy" -eq 1 ]; then
        if is_legacy_end "$line"; then in_legacy=0; fi
        continue
      fi
      if [ "$in_marked" -eq 1 ]; then
        if [ "$line" = '# <<< privileged-shell <<<' ]; then in_marked=0; fi
        continue
      fi
      if is_legacy_start "$line"; then
        in_legacy=1
        continue
      fi
      if [ "$line" = '# >>> privileged-shell >>>' ]; then
        if [ "$emitted" -eq 0 ]; then
          emit_block
          emitted=1
        fi
        in_marked=1
        continue
      fi
      printf '%s\n' "$line"
    done < "$src_file"
    if [ "$in_legacy" -eq 1 ]; then
      printf '%s: legacy privileged-shell block is not closed in %s; no changes made\n' "$prog" "$src_file" >&2
      return 1
    fi
    if [ "$in_marked" -eq 1 ]; then
      printf '%s: privileged-shell block is not closed in %s; no changes made\n' "$prog" "$src_file" >&2
      return 1
    fi
  fi
  if [ "$emitted" -eq 0 ]; then
    emit_block
  fi
}

# Print rc content with managed blocks removed; legacy lines are left alone.
transform_uninstall_rc() {
  local src_file=$1 line in_marked=0
  if [ -e "$src_file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      if [ "$in_marked" -eq 1 ]; then
        if [ "$line" = '# <<< privileged-shell <<<' ]; then in_marked=0; fi
        continue
      fi
      if [ "$line" = '# >>> privileged-shell >>>' ]; then
        in_marked=1
        continue
      fi
      printf '%s\n' "$line"
    done < "$src_file"
    if [ "$in_marked" -eq 1 ]; then
      printf '%s: privileged-shell block is not closed in %s; no changes made\n' "$prog" "$src_file" >&2
      return 1
    fi
  fi
}

rc_has_marked_block() {
  local src_file=$1 line
  [ -e "$src_file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = '# >>> privileged-shell >>>' ]; then return 0; fi
  done < "$src_file"
  return 1
}

file_ends_with_newline() {
  local f=$1 last
  if [ ! -s "$f" ]; then return 0; fi
  last=$(tail -c 1 "$f")
  [ -z "$last" ]
}

unique_backup_path() {
  local base=$1 candidate=$1 n=1
  while [ -e "$candidate" ] || [ -L "$candidate" ]; do
    candidate="${base}-${n}"
    n=$((n + 1))
  done
  printf '%s\n' "$candidate"
}

make_rc_temp() {
  local rc_file=$1 rc_dir
  rc_dir=$(dirname -- "$rc_file")
  mktemp "$rc_dir/.privileged-shell-rc.XXXXXX"
}

# ------------------------------------------------------------------ actions --

install_runner() {
  local dest="$bin/staged" backup tmpr
  if [ "$dry_run" -eq 1 ]; then
    [ -d "$bin" ] || printf 'Would create directory %s\n' "$bin"
  else
    [ -d "$bin" ] || mkdir -p "$bin" || die "cannot create directory: $bin"
  fi

  if [ -e "$dest" ] && cmp -s "$src" "$dest" 2>/dev/null; then
    printf '%s is up to date\n' "$dest"
    return 0
  fi
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    backup=$(unique_backup_path "$dest.bak-$run_stamp")
    if [ "$dry_run" -eq 1 ]; then
      printf 'Would back up %s to %s\n' "$dest" "$backup"
    else
      cp -pL "$dest" "$backup" || die "cannot back up $dest to $backup"
      printf 'Backed up %s to %s\n' "$dest" "$backup"
    fi
  fi
  if [ "$dry_run" -eq 1 ]; then
    printf 'Would install %s\n' "$dest"
    return 0
  fi

  tmpr=$(mktemp "$bin/.staged.XXXXXX") || die "cannot create temp file in $bin"
  tmp=$tmpr
  cp "$src" "$tmpr" || die "cannot copy staged runner to $tmpr"
  chmod 0755 "$tmpr" || die "cannot set mode on $tmpr"
  mv -f "$tmpr" "$dest" || die "cannot install $dest"
  tmp=''
  printf 'Installed %s\n' "$dest"
}

create_default_root() {
  local state_home dir
  state_home=${XDG_STATE_HOME:-$HOME/.local/state}
  dir="$state_home/privileged-shell/tasks"
  if [ -d "$dir" ]; then
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    printf 'Would create task root %s (mode 700)\n' "$dir"
    return 0
  fi
  ( umask 077; mkdir -p "$dir" ) || die "cannot create task root: $dir"
  chmod 700 "$dir" || die "cannot set mode 700 on task root: $dir"
  printf 'Created task root %s\n' "$dir"
}

install_rc() {
  local rc_file=$1 rc_dir rc_existed=0 backup new_content old_content
  rc_dir=$(dirname -- "$rc_file")
  if [ ! -d "$rc_dir" ]; then
    if [ "$dry_run" -eq 1 ]; then
      printf 'Would create directory %s\n' "$rc_dir"
    else
      mkdir -p "$rc_dir" || die "cannot create directory: $rc_dir"
    fi
  fi

  if [ "$dry_run" -eq 1 ]; then
    if [ -e "$rc_file" ]; then
      if ! new_content=$(transform_install_rc "$rc_file"); then
        exit 1
      fi
      if ! old_content=$(cat "$rc_file"); then
        die "cannot read $rc_file"
      fi
      if [ "$old_content" = "$new_content" ] && file_ends_with_newline "$rc_file"; then
        printf '%s is up to date\n' "$rc_file"
        return 0
      fi
      backup=$(unique_backup_path "$rc_file.bak-$run_stamp")
      printf 'Would back up %s to %s\n' "$rc_file" "$backup"
      printf 'Would update %s\n' "$rc_file"
    else
      if ! transform_install_rc "$rc_file" >/dev/null; then
        exit 1
      fi
      printf 'Would create %s\n' "$rc_file"
    fi
    return 0
  fi

  if [ -e "$rc_file" ]; then rc_existed=1; fi
  tmp=$(make_rc_temp "$rc_file") || die "cannot create temp file in $rc_dir"
  if ! transform_install_rc "$rc_file" > "$tmp"; then
    rm -f "$tmp"
    tmp=''
    exit 1
  fi
  if [ "$rc_existed" -eq 1 ] && cmp -s "$tmp" "$rc_file"; then
    rm -f "$tmp"
    tmp=''
    printf '%s is up to date\n' "$rc_file"
    return 0
  fi
  if [ "$rc_existed" -eq 1 ]; then
    backup=$(unique_backup_path "$rc_file.bak-$run_stamp")
    cp -Lp "$rc_file" "$backup" || die "cannot back up $rc_file to $backup"
    printf 'Backed up %s to %s\n' "$rc_file" "$backup"
  fi
  cat "$tmp" > "$rc_file" || die "cannot write $rc_file"
  rm -f "$tmp"
  tmp=''
  if [ "$rc_existed" -eq 1 ]; then
    printf 'Updated %s\n' "$rc_file"
  else
    printf 'Created %s\n' "$rc_file"
  fi
}

uninstall_runner() {
  local dest="$bin/staged"
  if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    printf 'Would remove %s\n' "$dest"
    return 0
  fi
  rm -f "$dest" || die "cannot remove $dest"
  printf 'Removed %s\n' "$dest"
}

uninstall_rc() {
  local rc_file=$1 rc_dir backup
  if [ ! -e "$rc_file" ] && [ ! -L "$rc_file" ]; then
    return 0
  fi
  if ! rc_has_marked_block "$rc_file"; then
    return 0
  fi
  if [ "$dry_run" -eq 1 ]; then
    backup=$(unique_backup_path "$rc_file.bak-$run_stamp")
    printf 'Would back up %s to %s\n' "$rc_file" "$backup"
    printf 'Would remove privileged-shell block from %s\n' "$rc_file"
    return 0
  fi
  rc_dir=$(dirname -- "$rc_file")
  tmp=$(make_rc_temp "$rc_file") || die "cannot create temp file in $rc_dir"
  if ! transform_uninstall_rc "$rc_file" > "$tmp"; then
    rm -f "$tmp"
    tmp=''
    exit 1
  fi
  backup=$(unique_backup_path "$rc_file.bak-$run_stamp")
  cp -Lp "$rc_file" "$backup" || {
    rm -f "$tmp"
    tmp=''
    die "cannot back up $rc_file to $backup"
  }
  printf 'Backed up %s to %s\n' "$rc_file" "$backup"
  if ! cat "$tmp" > "$rc_file"; then
    rm -f "$tmp"
    tmp=''
    die "cannot write $rc_file"
  fi
  rm -f "$tmp"
  tmp=''
  printf 'Removed privileged-shell block from %s\n' "$rc_file"
}

if [ "$uninstall" -eq 1 ]; then
  uninstall_rc "$rc"
  uninstall_runner
  exit 0
fi

[ -f "$src" ] || die "staged runner not found next to installer: $src"
if ! validate_rc_install "$rc"; then
  exit 1
fi

install_runner
if [ "$opt_root_set" -eq 0 ]; then
  create_default_root
fi
install_rc "$rc"
exit 0
