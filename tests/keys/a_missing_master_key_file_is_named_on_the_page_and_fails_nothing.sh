#!/usr/bin/env bash
# Spec: OPS-90: a missing master-key file.
# Drive scripts/keys_check.sh with a master-key file that is missing, one that is empty, one that is unreadable and a
# master-key path that is a directory: the exit is 0, the page is written and names the file as missing, empty or
# unreadable, every key's section is there, and the run creates or changes no master-key file.
# Usage: tests/keys/a_missing_master_key_file_is_named_on_the_page_and_fails_nothing.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in missing empty unreadable a_directory; do
  fresh_world
  case "$scenario" in
    empty) master_keys_file_holds "" ;;
    a_directory) mkdir -p "$master_keys_path" ;;
  esac
  if [ "$scenario" = unreadable ]; then
    master_keys_file_holds "a master key's account"
    chmod 000 "$master_keys_path"
    ! [ -r "$master_keys_path" ] || fail "the cell needs a user that root's rights do not cover"
  fi
  run_keys_check
  echo "$scenario"
  expect_exit 0
  grep -q "master-keys.md is missing, empty or unreadable" "$page_file" || fail "$scenario: the page does not name the file: $(<"$page_file")"
  [ "$(grep -c '<section>' "$page_file")" = "$(yq '.keys | length' "$key_table")" ] || fail "$scenario: a key's section is missing"
  case "$scenario" in
    missing) [ ! -e "$master_keys_path" ] || fail "the run created the master-key file" ;;
    empty) [ ! -s "$master_keys_path" ] || fail "the run wrote the master-key file" ;;
    a_directory) [ -d "$master_keys_path" ] && [ -z "$(ls -A "$master_keys_path")" ] || fail "the run changed the directory at the master-key path" ;;
    unreadable) [ "$(stat -c %a "$master_keys_path")" = 0 ] || fail "the run changed the mode of the master-key file" ;;
  esac
done
