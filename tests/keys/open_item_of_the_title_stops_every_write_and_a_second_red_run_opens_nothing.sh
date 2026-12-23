#!/usr/bin/env bash
# Spec: OPS-35: one step item per red key.
# Drive scripts/keys_check.sh against a red key twice: the first run opens the step, the second reads the board, finds
# the item of the row's title open and writes nothing; an open item of that title that holds no step stops the write
# too, while open items of other titles do not.
# Usage: tests/keys/open_item_of_the_title_stops_every_write_and_a_second_red_run_opens_nothing.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

fresh_world
cloudflare_says 200 true disabled ""
board_holds_item "Another item of the board"
run_keys_check
expect_exit 0
expect_line "keys:check: $(row_value name) item opened"
expect_step_of_the_row "disabled"
run_keys_check
echo "the second run"
expect_exit 0
expect_line "keys:check: $(row_value name) item exists"
[ "$(grep -c '^aco ' "$state/calls")" = 1 ] || fail "the second run called aco again: $(<"$state/calls")"

fresh_world
cloudflare_says 200 true disabled ""
board_holds_item "$(row_value step_title)"
run_keys_check
echo "an open item without the step"
expect_exit 0
expect_line "keys:check: $(row_value name) item exists"
expect_calls "mise run cloudflare:token-file" curl "gh issue list"

for key_under_test in litellm-anthropic-key alertmanager-mail-password; do
  fresh_world
  case "$key_under_test" in
    litellm-anthropic-key) litellm_says anthropic 401 '{"type":"error","error":{"type":"authentication_error"}}' ;;
    *) mail_secret_says empty ;;
  esac
  board_holds_item "$(row_value step_title)"
  run_keys_check
  echo "$key_under_test"
  expect_exit 0
  expect_line "keys:check: $key_under_test item exists"
  expect_no_aco_call
done
