#!/usr/bin/env bash
# Spec: OPS-27, OPS-28, OPS-29: a row names a verify kind, never a host.
# Drive scripts/keys_check.sh over the real table: the table names no host, each value goes only to curl's stdin, and
# each of the two requests curl makes is a TLS-only request to its issuer's API host.
# Usage: tests/keys/table_names_no_host_and_each_issuer_is_asked_only_at_its_api_host.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

[ "$(yq -r '.keys[] | keys | .[]' "$key_table" | grep -ciE 'host|url|endpoint')" = 0 ] || fail "a row of the table names a host"
fresh_world
key_under_test=
run_keys_check
expect_exit 0
[ "$(grep -c '^curl$' "$state/calls")" = 2 ] || fail "curl did not run twice: $(<"$state/calls")"
for issuer_host in cloudflare:api.cloudflare.com github:api.github.com; do
  request="$(grep -F "https://${issuer_host#*:}/" "$state/records/curl.argv")" || fail "curl asked no ${issuer_host#*:}: $(<"$state/records/curl.argv")"
  [ "$(wc -l <<<"$request")" = 1 ] || fail "curl asked ${issuer_host#*:} more than once"
  grep -qE -- '--proto =https .*--config -' <<<"$request" || fail "curl's request to ${issuer_host#*:} is no TLS request with its header on stdin: $request"
  expect_value_reached "${issuer_host%%:*}"
done
