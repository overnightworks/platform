#!/usr/bin/env bash
# Drive scripts/keys_check.sh over the real table: the table names no host, the value goes only to curl's stdin, and the
# one request curl makes is a TLS-only request to Cloudflare's API host.
# Usage: tests/keys/table_names_no_host_and_cloudflare_is_asked_only_at_its_api_host.sh
# Proves docs/operations.md OPS-27: a row names a verify kind, never a host.
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

[ "$(yq -r '.keys[] | keys | .[]' "$key_table" | grep -ciE 'host|url|endpoint')" = 0 ] || fail "a row of the table names a host"
fresh_world
run_keys_check
expect_exit 0
[ "$(grep -c '^curl$' "$state/calls")" = 1 ] || fail "curl did not run once: $(<"$state/calls")"
tr '\n' ' ' <"$state/records/curl.argv" | grep -qE -- '--proto =https .*https://api\.cloudflare\.com/' || fail "curl's request is no TLS request to Cloudflare's API: $(<"$state/records/curl.argv")"
expect_value_reached_cloudflare
