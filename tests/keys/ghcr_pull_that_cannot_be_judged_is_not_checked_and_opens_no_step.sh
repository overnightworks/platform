#!/usr/bin/env bash
# Spec: OPS-60, OPS-38: not checked.
# Drive scripts/keys_check.sh on ghcr-pull against a kubectl that cannot read the Secret, a GitHub that does not answer
# (curl fails, or runs past the read bound), answers any status but 200 or 401 (5xx, 403, 429) or names an end date that
# is no date: the key is "not checked", the exit is 1, and neither the board is read nor a step written.
# Usage: tests/keys/ghcr_pull_that_cannot_be_judged_is_not_checked_and_opens_no_step.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=ghcr-pull
for scenario in kubectl-fails fails hangs 500 502 403 429 end-date-is-no-date; do
  fresh_world
  case "$scenario" in
    kubectl-fails) kubectl_fails ;;
    fails) github_does_not_answer fail ;;
    hangs) github_does_not_answer hang ;;
    500 | 502 | 403 | 429) github_says "$scenario" "" ;;
    end-date-is-no-date) github_says 200 "sometime next year" ;;
  esac
  read_timeout_seconds=1 run_keys_check
  echo "$scenario"
  expect_exit 1
  grep -q "^keys:check: $(row_value name) not checked: " <<<"$run_output" || fail "$scenario: the output does not say not checked: $run_output"
  if [ "$scenario" = kubectl-fails ]; then
    expect_calls kubectl
  else
    expect_calls kubectl curl
  fi
done
