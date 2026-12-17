---
name: Privileged Shell Workflow
description: Any terminal step the user must run on any host, including sudo, password or vault unlock, interactive login, or a one-off script that needs secrets the agent must not see.
---

# Privileged Shell Workflow

## When to use

Use this whenever the next step must run in the user's terminal on any host:
`sudo` commands, unlocking a password manager or vault, interactive login, a
one-off script that needs secrets the agent must not see, or privileged
inspection. It is not limited to `sudo` and not limited to one machine.

The agent cannot enter or handle passwords, vault unlock secrets, tokens, or
interactive login credentials. Prepare scripts for the user to run
interactively instead of asking for credentials or trying to capture them, then
watch the resulting log instead of asking the user to report back.

When asking the user to run anything in a terminal, use this workflow instead of
pasting ad-hoc commands or asking for passwords.

## Safety and scope

- Separate read-only inspection from changes, and label each clearly.
- Before preparing a script that changes state, confirm the user's request authorizes the exact operation and target. Ask if the scope is ambiguous.
- Determine how to undo the change before preparing the apply script. If it cannot be safely reversed, explain that and ask how the user wants to proceed; do not invent a misleading or destructive revert.
- Preserve unrelated configuration and state. Do not change sudoers or broaden privileges unless explicitly requested.
- Never ask for, read, capture, or store passwords, vault unlock secrets, tokens, or interactive login credentials. Never run a prepared script yourself, and never edit, move, or rename a task directory while its script may still be running.

## Task layout

Create one directory per task in the task root: `$STAGED_ROOT` when set,
otherwise `${XDG_STATE_HOME:-$HOME/.local/state}/privileged-shell/tasks`. Name it
with one filename-safe UTC timestamp (`YYYYMMDDTHHMMSSZ`) and a brief kebab-case
description, holding exactly one apply/revert pair:

```
<task_root>/20261010T161800Z_firewall-rule/
    20261010T161800Z_firewall-rule_apply.sh   (+ .log)
    20261010T161800Z_firewall-rule_revert.sh  (+ .log)

pattern: <UTC-timestamp>_<kebab-description>_<apply|revert>.<sh|log>
```

Create the directory with private permissions, and use private permissions for
scripts, logs, and state (on a cross-user host, private to the shared group; see
"Cross-user hosts"). Fail rather than overwrite an existing task directory or
file, keep every rollback state file in the same directory, and do not create a
duplicate `.txt` report.

The **apply** script performs only the authorized request. For a read-only task
it runs the requested diagnostics without changing state. For a change it
records any non-secret pre-change state needed for rollback in a private state
file in the task directory; the **revert** script uses that state and checks
that the expected change is present before undoing it. For a read-only task the
revert is a harmless no-op that records that no changes were made.

## Script rules

Both scripts must:

- Use strict Bash: `set -Eeuo pipefail`.
- Be executable (`0700`; `0750` on a cross-user host with a shared group).
- Start with a leading comment describing what the script does. The runner shows the full leading comment wrapped to the terminal width before approval, so make that comment accurate and specific.
- Resolve `task_dir` and `log` from the runner's environment variables (below), with a fallback to the script's own directory.
- Create their own `.log` and refuse to overwrite an existing file or symlink. Never pre-create a log or write into the task directory from outside the script.
- Keep logs and state private: use `umask 077` locally, or `umask 027` on a shared host (the runner sets this for you; do not widen or override it on a shared host).
- Print `OK: ...` as the final line on success, and `FAILED: ...` on failure (for example from an `EXIT` trap on non-zero status).
- Never log secrets, tokens, passwords, or credential material.
- Invoke `sudo` interactively when needed, preserve an interactive terminal for prompts, and never redirect or record password input. Do not run them with `sudo` in a way that makes outputs or files root-owned unless that is necessary and handled deliberately.

The runner copies the approved script to a private temporary directory and runs that copy, exporting:

- `STAGED_TASK_DIR` — the task directory.
- `STAGED_SCRIPT_PATH` — the original script path in the task directory.
- `STAGED_LOG` — the log path in the task directory.
- `STAGED_MODE` — `apply` or `revert`.

Use this header pattern:

```bash
task_dir="${STAGED_TASK_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)}"
name="${BASH_SOURCE[0]##*/}"; stem="${name%.sh}"
log="${STAGED_LOG:-$task_dir/$stem.log}"
if [[ -e "$log" || -L "$log" ]]; then echo "FAILED: log already exists: $log" >&2; exit 1; fi
( set -C; : > "$log" ) || { echo "FAILED: cannot create log: $log" >&2; exit 1; }
exec > >(tee -a "$log") 2>&1
trap 'rc=$?; if [[ $rc -ne 0 ]]; then echo "FAILED: unexpected exit $rc" >&2; fi' EXIT
```

Portability: scripts must run with Bash 3.2 on macOS and Linux. Avoid `mapfile`, associative arrays, `stat -c`, `date -d`, and GNU-only flags; use portable fallbacks (for example `stat -f` on macOS or plain shell tests).

## Approval and running

The runner is installed at `~/.local/bin/staged`, with shell functions in `~/.bashrc` or `~/.zshrc`:

```
sapp    run the newest *_apply.sh in the task root
srev    run *_revert.sh of the newest task that shows an applied *.log
slist   list tasks with age and applied state
```

Before running, `staged` shows a short approval screen:

```
  14 min ago · server cross-user setup

  Creates the shared task folder, installs the updated runner and
  shell block, and syncs the skill clone.

  Enter run · d details · any other key aborts
```

- Line 1 is the age of the script that runs (green under 1 hour, yellow
  under 1 day, red older) and the readable task name: the UTC timestamp prefix
  is dropped and dashes/underscores become spaces. Revert screens add `revert`
  to the name.
- Next is the full leading description comment, reflowed and wrapped to the
  terminal width.
- Only when the task is already applied is there one red line:
  `⚠ Already applied <local day/time>. Enter runs it again.` Nothing about
  applied state appears otherwise.
- Enter runs the task, `d` prints the details (task directory, script path,
  log path, local creation time, SHA-256) and prompts again, and any other key
  aborts.

Times are local. Color is used only when stdout is a terminal and `NO_COLOR`
is unset. The runner executes a private copy of the approved script, so the
agent cannot swap it between approval and run. `sapp -n` is a dry run that
prints the same screen plus the details and runs nothing. Use `sapp --show` to
print the script copy before confirming, and `sapp --expect <sha256>` to make
the run match the hash shown by an earlier `-n` check.

`srev` picks the newest task that shows an applied `.log`. If none does, it warns and falls back to the newest task with a revert script; pass an explicit selector if you want to avoid that fallback. Point the user at these commands rather than pasting a path, and say which one to run.

Install or update with `scripts/install.sh [--shell bash|zsh] [--root DIR] [--shared]`:

- Installs the runner and an idempotent marked block in `~/.bashrc` or `~/.zshrc`, backing up the file first.
- `--uninstall` removes the marked block and the runner.
- `--root DIR` sets `STAGED_ROOT` to an absolute custom task root.
- `--shared` sets `STAGED_SHARED=1`, so child scripts run with umask `027` and cross-user logs and state are group-readable but not group-writable.

## Watching the log

`~/.agents/skills/privileged-shell/scripts/watch-staged-log.sh` is a read-only
watcher for the handoff. It works on Linux and macOS, needs no systemd unless
`--unit-glob` is used, waits for the log to appear, and then reports `STARTED`,
`OUTCOME`, and `LOG TAIL`:

```
~/.agents/skills/privileged-shell/scripts/watch-staged-log.sh \
  --log    "$task/<task>_apply.log" \
  --script "$task/<task>_apply.sh" \
  --success '^OK:' --failure '^FAILED:' \
  [--unit-glob 'apt-batch-*'] [--timeout 3600]
```

- Pass the exact marker regexes the scripts use. If a pair has no marker line, add one in future pairs.
- It waits for the log before treating the task as started, so the user may still be at the Enter or sudo prompt when it is armed. The timeout (default 3600s) also covers that wait; raise it if the user may take longer.
- `--poll` (default 2s) and `--tail` (default 40 lines) control how often it checks and how much log it prints at the end.
- `--unit-glob` is Linux/systemd-only, for scripts that detach work into a transient `systemd-run` unit; omit it on macOS.
- It never runs scripts, writes to the task directory, or modifies the log; it only reads with `stat`, `grep`, `tail`, `pgrep`, and optionally `systemctl`.
- Run it on the host that owns the log, as a user who can read it. For another host, arm it there, for example `ssh host -- ~/.agents/skills/privileged-shell/scripts/watch-staged-log.sh ...`; copy this single file over first if the skill is not installed there. It needs bash and standard file/process tools (`stat`, `tail`, `grep`, `pgrep`, `ps`), plus systemd only for `--unit-glob`.
- Exit codes: `0` success marker or detached unit succeeded, `1` failure marker / exit without a marker / failed unit, `2` usage error, `3` timeout, `4` log unreachable. `STARTED` also prints the log size and mtime, proving the log belongs to this run and not an earlier one.

Arm the watcher as a background command and expect a completion notification instead of a user reply. Never replace it with a foreground sleep or poll loop in the main conversation when the harness can run a background command and notify you.

## Cross-user hosts

When the agent and user are different accounts on the same host (for example a
shared host), use a task root both can use, such as
`/var/lib/privileged-shell/tasks` owned by `root:sharedgroup` with mode `2770`
(setgid), plus ACLs for both users or shared group membership.

- Creating the shared root, group and ACLs needs root, so it is itself a one-off
  handoff: stage an apply/revert pair and let the user run it.
- The agent creates each task directory with mode `2770` (setgid, group-writable
  so the user's runner can create logs and state) and scripts with mode `0750`
  (owner writable, group readable and executable), and uses `umask 027` so logs
  and state are group-readable but not group-writable. Scripts must not widen
  permissions further.
- Never put secrets in scripts or logs.
- The user installs the runner from their own copy of the skill with
  `scripts/install.sh --shell zsh|bash --root <shared root> --shared`. That
  exports `STAGED_ROOT=<shared root>` and `STAGED_SHARED=1` in their shell; the
  user runs `sapp`, `srev`, and `slist` there.
- Run the watcher as the agent against the log path under the shared root. If
  the host mounts `/proc` with `hidepid`, the agent cannot see the user's
  process; rely on the log markers or have the user run the watcher.
- The agent cannot write the user's home. If the shared root is not ready, stage
  in a directory the user can read and hand the user one exact command that runs
  the new runner against that root, for example
  `staged --root DIR apply` (or `bash /path/to/staged --root DIR apply`).
- Approval integrity on shared roots: the runner copies the script to a
  user-owned private temporary directory and shows its SHA-256 hash in the `d`
  details view, so agent edits after display do not change what runs. Check its
  hash matches any hash shown by an earlier dry run (`--expect <sha256>`).

## Handoff and verification

- Explain what the apply script does and what the revert script restores.
- Give the user the exact command to run, normally `sapp` (or `sapp -n` first, then `sapp --expect <hash>` to pin that copy), plus the log path.
- Arm the watcher in the background as part of the handoff, before or right after the user starts the script. Do not ask the user to reply "done" by default; the watcher's completion notification resumes you.
- When resumed, read the captured watcher output: `STARTED` confirms this run created the log, `OUTCOME` gives the marker or failure mode, and `LOG TAIL` is the evidence. `TIMEOUT`, `NO-MARKER`, or a log older than the handoff is not success. `DROPPED` means the script lost its terminal; read `UNIT RESULT` and the tail before calling the change done.
- Fallback only: if the harness cannot run background commands or notify you when one finishes, or the log is unreachable from where you run, say so plainly, ask the user to reply "done", and read the log only after that.
- Verify the result from the log and permitted read-only checks. Distinguish verified facts from assumptions, and report failures clearly.
- Keep scripts, logs, and rollback state until verification is complete. Do not clean them up unless the user asks, and do not remove a task directory while a watcher for it is still running.
