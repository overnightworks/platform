#!/usr/bin/env bash
# Drive scripts/keys_check.sh against Cloudflare's answer for an active token, the planted value in the token file: a
# token with no end date and one ending more than 30 days out are ok, the output holds the key's name and outcome only,
# the value reaches Cloudflare on curl's stdin, and neither the board is read nor a step written.
# Usage: tests/keys/active_token_with_a_far_or_no_end_date_is_ok_and_writes_nothing.sh
# Proves docs/operations.md OPS-27: the outcomes of keys:check.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

name="$(row_value name)"
for scenario in "no end date:" "an end date 31 days out:$(days_from_now 31)"; do
  fresh_world
  cloudflare_says 200 true active "${scenario#*:}"
  run_keys_check
  echo "${scenario%%:*}"
  expect_exit 0
  [ "$run_output" = "keys:check: $name ok" ] || fail "${scenario%%:*}: the output is not the name and ok: $run_output"
  expect_value_reached_cloudflare
  expect_calls "mise run cloudflare:token-file" curl
done
