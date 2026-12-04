#!/usr/bin/env bash
# Drive scripts/keys_check.sh against a Cloudflare that does not answer (curl fails, or runs past the read bound), answers
# HTTP 5xx or 429, or answers a body that is no verdict: the key is "not checked", the exit is 1, and neither the board
# is read nor a step written.
# Usage: tests/keys/cloudflare_that_does_not_answer_is_not_checked_and_opens_no_step.sh
# Proves docs/operations.md OPS-27: not checked.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in fails hangs 500 502 429 not-json no-verdict; do
  fresh_world
  case "$scenario" in
    fails) cloudflare_does_not_answer fail ;;
    hangs) cloudflare_does_not_answer hang ;;
    500 | 502 | 429) cloudflare_says_raw "$scenario" '{"success":false}' ;;
    not-json) cloudflare_says_raw 200 '<html>gateway</html>' ;;
    no-verdict) cloudflare_says_raw 200 '{"success":false,"result":null}' ;;
  esac
  read_timeout_seconds=1 run_keys_check
  echo "$scenario"
  expect_exit 1
  grep -q "^keys:check: $(row_value name) not checked: " <<<"$run_output" || fail "$scenario: the output does not say not checked: $run_output"
  expect_calls "mise run cloudflare:token-file" curl
done
