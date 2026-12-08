#!/usr/bin/env bash
# Spec: OPS-92: a page that cannot be written ends the run with 1.
# Drive scripts/keys_check.sh with a page path below a regular file, and with a master-key path that is a directory: every
# key is still checked and printed, the run names the page as not written, prints no file link, leaves an earlier page as it
# was and exits 1.
# Usage: tests/keys/a_page_that_cannot_be_written_ends_the_run_with_1.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in the_page_path_lies_below_a_file the_master_key_file_is_a_directory; do
  fresh_world
  if [ "$scenario" = the_page_path_lies_below_a_file ]; then
    page_file="$token_file/platform/keys.html"
  else
    mkdir -p "$master_keys_path" "$(dirname "$page_file")"
    echo "an earlier page" >"$page_file"
  fi
  run_keys_check
  echo "$scenario"
  expect_exit 1
  expect_line "keys:check: $(row_value name) ok"
  expect_error_line_with "the page was not written"
  ! grep -q "keys:check: page " <<<"$run_output" || fail "a link is printed for a page that was not written"
  [ "$scenario" = the_page_path_lies_below_a_file ] || [ "$(<"$page_file")" = "an earlier page" ] || fail "the earlier page was replaced"
  [ "$scenario" = the_page_path_lies_below_a_file ] || [ "$(find "$(dirname "$page_file")" -type f | wc -l)" = 1 ] || fail "a temporary page was left"
done
