#!/usr/bin/env bash
# Spec: OPS-27, OPS-28, OPS-29, OPS-100: a row names a verify kind, never a host.
# Drive scripts/keys_check.sh over the real table: the table names no host, each value goes only to curl's stdin, each
# of the two requests to an issuer is a TLS-only request to its API host, and each of the two through LiteLLM goes to the
# forward's port on 127.0.0.1 over no proxy, with the master key on curl's stdin.
# Usage: tests/keys/table_names_no_host_and_each_issuer_is_asked_only_at_its_api_host.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

[ "$(yq -r '.keys[] | keys | .[]' "$key_table" | grep -ciE 'host|url|endpoint')" = 0 ] || fail "a row of the table names a host"
fresh_world
run_keys_check
expect_exit 0
[ "$(grep -c '^curl$' "$state/calls")" = 4 ] || fail "curl did not run four times: $(<"$state/calls")"
for issuer_host in cloudflare:api.cloudflare.com github:api.github.com; do
  request="$(grep -F "https://${issuer_host#*:}/" "$state/records/curl.argv")" || fail "curl asked no ${issuer_host#*:}: $(<"$state/records/curl.argv")"
  [ "$(wc -l <<<"$request")" = 1 ] || fail "curl asked ${issuer_host#*:} more than once"
  grep -qE -- '--proto =https .*--header @-' <<<"$request" || fail "curl's request to ${issuer_host#*:} is no TLS request with its header on stdin: $request"
  expect_value_reached "${issuer_host%%:*}"
done
for provider in anthropic openai; do
  url="http://127.0.0.1:$forwarded_port/$provider/v1/models"
  request="$(grep -F -- "$url" "$state/records/curl.argv")" || fail "curl asked no $url: $(<"$state/records/curl.argv")"
  [[ $request == *"--proto =http --noproxy * "*"--header @- "*" $url" ]] ||
    fail "curl's request for $provider is no request past every proxy with its header on stdin: $request"
  version='--header anthropic-version: 2023-06-01 '
  if [ "$provider" = anthropic ]; then
    [[ $request == *"$version"* ]] || fail "the request for anthropic names no API version: $request"
  else
    [[ $request != *anthropic* ]] || fail "the request for openai names Anthropic's version: $request"
  fi
  expect_master_reached "$provider"
done
