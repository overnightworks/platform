#!/usr/bin/env bash
# Drive scripts/keys_check.sh with a token file that is missing, empty, blank or holds a character no token holds: the
# key is red naming the file, one step is opened, Cloudflare is not asked, and the exit is 0.
# Usage: tests/keys/missing_or_empty_token_file_is_red_and_never_asks_cloudflare.sh
# Proves docs/operations.md OPS-27: a red key's step.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in missing empty blank odd-character; do
  fresh_world
  case "$scenario" in
    missing) rm "$token_file" ;;
    empty) : >"$token_file" ;;
    blank) printf ' \t\n\n' >"$token_file" ;;
    odd-character) printf '%s"\nheader = "X-Other: 1\n' "$planted_value" >"$token_file" ;;
  esac
  run_keys_check
  echo "$scenario"
  expect_exit 0
  grep -q "^keys:check: $(row_value name) red: the file $token_file " <<<"$run_output" || fail "$scenario: the red line does not name the file: $run_output"
  expect_calls "mise run cloudflare:token-file" "gh issue list" "aco mcp"
  expect_step_of_the_row "$token_file"
done
