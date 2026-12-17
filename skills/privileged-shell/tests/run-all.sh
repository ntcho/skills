#!/usr/bin/env bash
# Run every tests/test-*.sh in this directory with bash. Bash 3.2 compatible.
set -u

test_dir=$(cd "$(dirname -- "$0")" && pwd)
total=0
passed=0
failed=0
failed_names=''

for f in "$test_dir"/test-*.sh; do
  [ -f "$f" ] || continue
  name=${f##*/}
  total=$((total + 1))
  printf '\n=== %s ===\n' "$name"
  if bash "$f"; then
    passed=$((passed + 1))
    printf 'PASS: %s\n' "$name"
  else
    rc=$?
    failed=$((failed + 1))
    failed_names="${failed_names} ${name}"
    printf 'FAIL: %s (exit %s)\n' "$name" "$rc"
  fi
done

if [ "$total" -eq 0 ]; then
  printf 'No tests found in %s\n' "$test_dir"
  exit 0
fi

printf '\nSummary: %d passed, %d failed, %d total\n' "$passed" "$failed" "$total"
if [ "$failed" -ne 0 ]; then
  printf 'Failed tests:%s\n' "$failed_names" >&2
  exit 1
fi
exit 0
