#!/usr/bin/env bash
# Spec: OPS-30: a value stays out of a trace and out of a child's environment.
# Drive scripts/keys_check.sh under bash -x, under SHELLOPTS=xtrace and under SHELLOPTS=allexport with every name the
# script keeps a key or an answer in planted in its environment, with keys red and with every key ok: no trace line is
# printed and no child holds a value, the master key or an answer in its environment, as the script reads them after
# switching tracing and allexport off and dropping the inherited names, whose export mark bash would otherwise keep.
# Usage: tests/keys/inherited_xtrace_or_allexport_leaves_the_value_out_of_traces_and_children.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for outcome in ok red; do
  fresh_world
  [ "$outcome" = ok ] || {
    cloudflare_says 200 true disabled ""
    github_says 401 ""
    litellm_says anthropic 401 "{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"$planted_answer\"}}"
    litellm_says openai 401 "{\"error\":{\"message\":\"$planted_answer\",\"code\":\"invalid_api_key\"}}"
  }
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
  extra_environment=(SHELLOPTS=allexport)
  for name in key_value decoded encoded_key encoded_config answer body; do extra_environment+=("$name=planted-by-the-environment"); done
  run_keys_check
  extra_environment=()
  echo "SHELLOPTS=allexport and the planted names, $outcome"
  expect_exit 0
done
