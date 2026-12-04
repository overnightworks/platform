#!/usr/bin/env bash
# Drive scripts/keys_check.sh against a red key whose board cannot be read (gh fails or prints no JSON), whose aco ends
# with an error or answers that its step tool refused: the exit is 1, the error names the step of the key, and the run
# ends without a second write.
# Usage: tests/keys/failing_gh_or_aco_exits_1_naming_the_step.sh
# Proves docs/operations.md OPS-27: a failing board.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in gh-fails gh-prints-no-json aco-exits aco-refuses; do
  fresh_world
  cloudflare_says 200 true disabled ""
  case "$scenario" in
    gh-fails) forge_fails ;;
    gh-prints-no-json) echo 'not json' >"$state/open_items.json" ;;
    aco-exits) aco_answers exit ;;
    aco-refuses) aco_answers error ;;
  esac
  run_keys_check
  echo "$scenario"
  expect_exit 1
  expect_error_line_with "keys:check: $(row_value name) step failed: "
  expect_line "keys:check: $(row_value name) red: Cloudflare reports the token as disabled"
  case "$scenario" in gh-*) expect_no_aco_call ;; esac
done
expect_error_line_with "the board refuses the step"
