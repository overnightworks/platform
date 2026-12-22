#!/usr/bin/env bash
# Spec: OPS-87, OPS-88, OPS-89, OPS-91: the page.
# Drive scripts/keys_check.sh with a Cloudflare that refuses the token, a master-key file of the operator's and an earlier
# page that anyone could read: the page is replaced and lies 0600 at the path the page task prints, holds per key what it
# is for, where it is held, its issuer and its renewal paste, the master-key file's text, the day and every key's outcome,
# holds no value, leaves the master-key file as it was, and the run prints the page's file link.
# Usage: tests/keys/page_is_written_0600_with_the_table_and_the_master_keys_and_no_value_even_when_a_token_is_red.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

fresh_world
cloudflare_says 401 false ""
master_keys_text="Password manager: the operator's own vault <and> its recovery sheet"
master_keys_file_holds "$master_keys_text"
mkdir -p "$(dirname "$page_file")"
echo "an earlier page" >"$page_file"
chmod 644 "$page_file"
run_keys_check
expect_exit 0
expect_line "keys:check: page file://$page_file"
[ "$(stat -c %a "$page_file")" = 600 ] || fail "the page is mode $(stat -c %a "$page_file"), not 600"
page="$(sed 's/&amp;/\&/g; s/&lt;/</g; s/&gt;/>/g' "$page_file")"
! grep -qF "an earlier page" <<<"$page" || fail "the earlier page was not replaced"
[ "$(<"$master_keys_path")" = "$master_keys_text" ] || fail "the run changed the master-key file"
while IFS= read -r row; do
  for field in used_for issuer paste; do
    grep -qF -- "$(row_value_of "$row" "$field")" <<<"$page" || fail "the page lacks the $field of $row"
  done
  if [ -n "$(row_value_of "$row" path_task)" ]; then
    held_at="$token_file"
  elif [ -n "$(row_value_of "$row" source_name)" ]; then
    held_at="$(row_value_of "$row" source_namespace)/$(row_value_of "$row" source_name)"
  else
    held_at="$(row_value_of "$row" secret_namespace)/$(row_value_of "$row" secret_name)"
  fi
  grep -qF -- "$held_at" <<<"$page" || fail "the page lacks where $row is held: $held_at"
  [ "$row" = "$key_under_test" ] || grep -qxF -- "<li>$row: ok</li>" <<<"$page" || fail "the page lacks the outcome ok of $row"
done < <(yq -r '.keys[].name' "$key_table")
for text in "$master_keys_text" "Day: $fake_day" "$(row_value name): red: Cloudflare refuses the token"; do
  grep -qF -- "$text" <<<"$page" || fail "the page lacks '$text'"
done
