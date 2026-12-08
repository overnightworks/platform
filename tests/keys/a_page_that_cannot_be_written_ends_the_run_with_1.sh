#!/usr/bin/env bash
# Spec: #1050 The page: a page that cannot be written ends the run with 1.
# Drive scripts/keys_check.sh with a page path below a regular file: every key is still checked and printed, the run names
# the page as not written, prints no file link and exits 1.
# Usage: tests/keys/a_page_that_cannot_be_written_ends_the_run_with_1.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

fresh_world
page_file="$token_file/platform/keys.html"
run_keys_check
expect_exit 1
expect_line "keys:check: $(row_value name) ok"
expect_error_line_with "the page was not written"
! grep -q "keys:check: page " <<<"$run_output" || fail "a link is printed for a page that was not written"
