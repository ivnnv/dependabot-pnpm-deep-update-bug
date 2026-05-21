#!/usr/bin/env bash
# Reproduces dependabot-core's deep_update_fallback corrupting pnpm-lock.yaml.
# Demonstrates that `pnpm update <dep> --depth Infinity --lockfile-only`
# (the command in `native_helpers.rb:run_pnpm_deep_update_command`) mutates
# package.json and rewrites unrelated `specifier:` fields in pnpm-lock.yaml.
# Adding --no-save eliminates both side effects.

set -uo pipefail

cd "$(dirname "$0")"

# Save the pristine package.json so each test starts from the same state.
cp package.json /tmp/repro-pristine-pkg.json

echo "pnpm version: $(pnpm --version)"
echo

# Fresh install of the lockfile from pristine package.json
rm -f pnpm-lock.yaml
pnpm install --lockfile-only >/dev/null 2>&1
cp pnpm-lock.yaml /tmp/repro-orig-lock.yaml

run_test () {
  local label="$1" ; shift
  cp /tmp/repro-pristine-pkg.json package.json
  cp /tmp/repro-orig-lock.yaml pnpm-lock.yaml
  echo "=== ${label} ==="
  echo "  command : pnpm $*"
  pnpm "$@" >/dev/null 2>&1
  local rewrites
  rewrites="$(diff -u /tmp/repro-orig-lock.yaml pnpm-lock.yaml | grep -cE '^[+-] *specifier:' || true)"
  local pkg_diff
  pkg_diff="$(diff -u /tmp/repro-pristine-pkg.json package.json | wc -l | tr -d ' ')"
  echo "  lockfile specifier rewrites : ${rewrites}"
  echo "  package.json diff lines     : ${pkg_diff}"
  if [ "${pkg_diff}" != "0" ]; then
    echo "  package.json delta:"
    diff -u /tmp/repro-pristine-pkg.json package.json | grep -E '^[+-] *"' | sed 's/^/    /'
  fi
  echo
}

run_test "Without --no-save (current dependabot behavior)" \
  update ws --depth Infinity --lockfile-only

run_test "With --no-save (proposed fix)" \
  update ws --depth Infinity --lockfile-only --no-save

# Restore pristine state
cp /tmp/repro-pristine-pkg.json package.json
cp /tmp/repro-orig-lock.yaml pnpm-lock.yaml
