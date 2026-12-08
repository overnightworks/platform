#!/usr/bin/env bash
# Spec: #1050 The page: a missing master-key file is named on the page and fails nothing.
# Drive scripts/keys_check.sh with a master-key file that is missing and with one that is empty: the exit is 0, the page is
# written and names the file as missing, empty or unreadable, and every key's section is there.
# Usage: tests/keys/a_missing_master_key_file_is_named_on_the_page_and_fails_nothing.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in missing empty; do
  fresh_world
  [ "$scenario" = missing ] || master_keys_file_holds ""
  run_keys_check
  echo "$scenario"
  expect_exit 0
  grep -q "master-keys.md is missing, empty or unreadable" "$page_file" || fail "$scenario: the page does not name the file: $(<"$page_file")"
  [ "$(grep -c '<section>' "$page_file")" = "$(yq '.keys | length' "$key_table")" ] || fail "$scenario: a key's section is missing"
done
