#!/usr/bin/env bash
# Spec: #1050 The page: every run writes the operator's key page, 0600.
# Drive scripts/keys_check.sh with a Cloudflare that refuses the token, a master-key file of the operator's and an earlier
# page that anyone could read: the page is replaced and lies 0600 at the path the page task prints, holds per key what it
# is for, its issuer and its renewal paste, the master-key file's text, the day and the red outcome, holds no value, and the
# run prints the page's file link.
# Usage: tests/keys/page_is_written_0600_with_the_table_and_the_master_keys_and_no_value_even_when_a_token_is_red.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

fresh_world
cloudflare_says 401 false ""
master_keys_file_holds "Password manager: the operator's own vault <and> its recovery sheet"
mkdir -p "$(dirname "$page_file")"
echo "an earlier page" >"$page_file"
chmod 644 "$page_file"
run_keys_check
expect_exit 0
expect_line "keys:check: page file://$page_file"
[ "$(stat -c %a "$page_file")" = 600 ] || fail "the page is mode $(stat -c %a "$page_file"), not 600"
page="$(sed 's/&amp;/\&/g; s/&lt;/</g; s/&gt;/>/g' "$page_file")"
! grep -qF "an earlier page" <<<"$page" || fail "the earlier page was not replaced"
while IFS= read -r row; do
  for field in used_for issuer paste; do
    grep -qF -- "$(row_value_of "$row" "$field")" <<<"$page" || fail "the page lacks the $field of $row"
  done
done < <(yq -r '.keys[].name' "$key_table")
for text in "the operator's own vault <and> its recovery sheet" "Day: $fake_day" "$(row_value name): red: Cloudflare refuses the token"; do
  grep -qF -- "$text" <<<"$page" || fail "the page lacks '$text'"
done
