#!/usr/bin/env bash
# Spec: #1050 The page: the same table, master-key file, outcomes and day give the same bytes.
# Drive scripts/keys_check.sh twice in the same world, once with every key ok and once with a red key whose item the first
# run opened: each pair of pages is byte for byte the same, and a page of another day differs.
# Usage: tests/keys/the_same_inputs_and_day_give_the_same_page_bytes.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

for scenario in ok red; do
  fresh_world
  master_keys_file_holds "Age key: a copy in the vault"
  [ "$scenario" = ok ] || cloudflare_says 200 true disabled ""
  run_keys_check
  first_page="$(<"$page_file")"
  run_keys_check
  echo "$scenario"
  [ "$(<"$page_file")" = "$first_page" ] || fail "$scenario: the second page differs from the first"
done
fake_day=2026-12-09
run_keys_check
[ "$(<"$page_file")" != "$first_page" ] || fail "the page of another day is the same"
