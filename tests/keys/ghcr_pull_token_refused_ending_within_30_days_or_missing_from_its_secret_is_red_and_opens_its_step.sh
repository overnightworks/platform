#!/usr/bin/env bash
# Spec: OPS-57, OPS-58, OPS-59, OPS-34: a red key's step.
# Drive scripts/keys_check.sh on ghcr-pull against a token GitHub refuses (HTTP 401), a token whose end-date header names a
# day within 30 days, and a Secret copy that holds no token (an empty password, no entry for ghcr.io, a character no token
# holds, no JSON): each is red with one step opened on the board, GitHub is asked only when the Secret holds a token, and
# the exit is 0.
# Usage: tests/keys/ghcr_pull_token_refused_ending_within_30_days_or_missing_from_its_secret_is_red_and_opens_its_step.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=ghcr-pull
name="$(row_value name)"
secret="$(row_value secret_namespace)/$(row_value secret_name)"
ending="$(github_end_date_in 29)"
for scenario in refused ends-within-30-days empty-password no-entry odd-character not-json; do
  fresh_world
  case "$scenario" in
    refused) github_says 401 "" ;;
    ends-within-30-days) github_says 200 "$ending" ;;
    empty-password) secret_holds "" ;;
    no-entry) secret_holds_config '{"auths":{"docker.io":{"password":"another-registries-token"}}}' ;;
    odd-character) secret_holds "$planted_value\"
header = \"X-Other: 1" ;;
    not-json) secret_holds_config 'not json' ;;
  esac
  run_keys_check
  echo "$scenario"
  expect_exit 0
  case "$scenario" in
    refused)
      expect_line "keys:check: $name red: GitHub refuses the token"
      expect_calls kubectl curl "gh issue list" "aco mcp"
      expect_step_of_the_row "GitHub" ;;
    ends-within-30-days)
      expect_line "keys:check: $name red: the token ends on ${ending%% *}"
      expect_calls kubectl curl "gh issue list" "aco mcp"
      expect_step_of_the_row "${ending%% *}" ;;
    odd-character)
      expect_line "keys:check: $name red: the Secret $secret holds a character outside a token's"
      expect_calls kubectl "gh issue list" "aco mcp"
      expect_step_of_the_row "$secret" ;;
    *)
      expect_line "keys:check: $name red: the Secret $secret is missing, empty or unreadable"
      expect_calls kubectl "gh issue list" "aco mcp"
      expect_step_of_the_row "$secret" ;;
  esac
done
