#!/usr/bin/env bash
# Spec: OPS-56, OPS-57, OPS-58: ok.
# Drive scripts/keys_check.sh on ghcr-pull against GitHub's answer for a token whose Secret copy holds the planted value:
# a token with no end-date header and one ending more than 30 days out are ok, the output holds the key's name and outcome
# only, the value reaches GitHub on curl's stdin and no argument, and neither the board is read nor a step written.
# Usage: tests/keys/ghcr_pull_token_with_no_end_date_or_one_far_out_is_ok_and_writes_nothing.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=ghcr-pull
name="$(row_value name)"
for scenario in "no end date:" "an end date 31 days out:$(github_end_date_in 31)"; do
  fresh_world
  github_says 200 "${scenario#*:}"
  run_keys_check
  echo "${scenario%%:*}"
  expect_exit 0
  [ "$run_output" = "keys:check: $name ok" ] || fail "${scenario%%:*}: the output is not the name and ok: $run_output"
  expect_value_reached github
  expect_calls kubectl curl
done
