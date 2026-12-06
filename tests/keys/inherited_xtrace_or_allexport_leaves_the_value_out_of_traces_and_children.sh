#!/usr/bin/env bash
# Spec: OPS-30: the value stays out of a trace and out of a child's environment.
# Drive scripts/keys_check.sh under bash -x, under SHELLOPTS=xtrace and under SHELLOPTS=allexport with a planted key_value
# in its environment, for a red and an ok key of each row: no trace line is printed and no child holds the value in its
# environment, as the script reads the value after switching tracing and allexport off and dropping an inherited key_value.
# Usage: tests/keys/inherited_xtrace_or_allexport_leaves_the_value_out_of_traces_and_children.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for key_under_test in cloudflare-zone-token ghcr-pull; do
  for outcome in ok red; do
    fresh_world
    [ "$outcome" = ok ] || { cloudflare_says 200 true disabled ""; github_says 401 ""; }
    scenario_name="$key_under_test, $outcome"
    bash_options=(-x)
    run_keys_check
    bash_options=()
    echo "bash -x, $scenario_name"
    expect_exit 0
    ! grep -q '^+' <<<"$run_errors" || fail "bash -x, $scenario_name: the errors hold a trace line: $run_errors"
    extra_environment=(SHELLOPTS=xtrace)
    run_keys_check
    extra_environment=()
    echo "SHELLOPTS=xtrace, $scenario_name"
    expect_exit 0
    ! grep -q '^+' <<<"$run_errors" || fail "SHELLOPTS=xtrace, $scenario_name: the errors hold a trace line: $run_errors"
    extra_environment=(SHELLOPTS=allexport key_value=planted-by-the-environment)
    run_keys_check
    extra_environment=()
    echo "SHELLOPTS=allexport and key_value, $scenario_name"
    expect_exit 0
  done
done
