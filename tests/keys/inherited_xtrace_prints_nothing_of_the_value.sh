#!/usr/bin/env bash
# Drive scripts/keys_check.sh under bash -x, and under SHELLOPTS=xtrace, for a red and an ok key: no trace line is printed,
# so the value, which the script reads after switching tracing off, is in none.
# Usage: tests/keys/inherited_xtrace_prints_nothing_of_the_value.sh
# Proves docs/operations.md OPS-27: the value stays out of a trace.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for outcome in ok red; do
  fresh_world
  [ "$outcome" = ok ] || cloudflare_says 200 true disabled ""
  bash_options=(-x)
  run_keys_check
  bash_options=()
  echo "bash -x, $outcome"
  expect_exit 0
  ! grep -q '^+' <<<"$run_errors" || fail "bash -x, $outcome: the errors hold a trace line: $run_errors"
  extra_environment=(SHELLOPTS=xtrace)
  run_keys_check
  extra_environment=()
  echo "SHELLOPTS=xtrace, $outcome"
  expect_exit 0
  ! grep -q '^+' <<<"$run_errors" || fail "SHELLOPTS=xtrace, $outcome: the errors hold a trace line: $run_errors"
done
