#!/usr/bin/env bash
# Spec: OPS-30: the value stays out of a trace and out of a child's environment.
# Drive scripts/keys_check.sh under bash -x, under SHELLOPTS=xtrace and under SHELLOPTS=allexport with a planted key_value
# in its environment, with every key red and with every key ok: no trace line is printed and no child holds the value in its
# environment, as the script reads the value after switching tracing and allexport off and dropping an inherited key_value.
# Usage: tests/keys/inherited_xtrace_or_allexport_leaves_the_value_out_of_traces_and_children.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for outcome in ok red; do
  fresh_world
  [ "$outcome" = ok ] || { cloudflare_says 200 true disabled ""; github_says 401 ""; }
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
  extra_environment=(SHELLOPTS=allexport key_value=planted-by-the-environment)
  run_keys_check
  extra_environment=()
  echo "SHELLOPTS=allexport and key_value, $outcome"
  expect_exit 0
done
