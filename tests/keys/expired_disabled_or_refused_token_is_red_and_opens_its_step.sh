#!/usr/bin/env bash
# Drive scripts/keys_check.sh against Cloudflare's answers for an expired, a disabled and a refused token (HTTP 401 and
# 403): each is red with one step opened on the board, and the exit is 0.
# Usage: tests/keys/expired_disabled_or_refused_token_is_red_and_opens_its_step.sh
# Proves docs/operations.md OPS-27: a red key's step.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in expired disabled refused-401 refused-403; do
  fresh_world
  case "$scenario" in
    expired | disabled) cloudflare_says 200 true "$scenario" "" ;;
    *) cloudflare_says_raw "${scenario#refused-}" '{"success":false,"errors":[{"code":1000,"message":"Invalid API Token"}],"result":null}' ;;
  esac
  run_keys_check
  echo "$scenario"
  expect_exit 0
  expect_line "keys:check: $(row_value name) red: $(case "$scenario" in refused-*) echo "Cloudflare refuses the token" ;; *) echo "Cloudflare reports the token as $scenario" ;; esac)"
  expect_value_reached_cloudflare
  expect_step_of_the_row "Cloudflare"
done
