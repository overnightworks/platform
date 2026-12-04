#!/usr/bin/env bash
# Drive scripts/keys_check.sh against Cloudflare's answer for an active token that ends within 30 days: the key is red
# with the end date Cloudflare names, exactly one step is opened on platform's board with the row's title, step line and
# paste and the end date as its purpose, the exit is 0, and the value is in no field of the step.
# Usage: tests/keys/token_ending_within_30_days_is_red_and_opens_its_step.sh
# Proves docs/operations.md OPS-27: a red key's step.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

fresh_world
ending="$(days_from_now 29)"
cloudflare_says 200 true active "$ending"
run_keys_check
expect_exit 0
expect_line "keys:check: $(row_value name) red: the token ends on ${ending%%T*}"
expect_line "keys:check: $(row_value name) item opened"
expect_calls "mise run cloudflare:token-file" curl "gh issue list" "aco mcp"
expect_step_of_the_row "${ending%%T*}"
