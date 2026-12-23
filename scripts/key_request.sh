# shellcheck shell=bash
# Sourced by the key check (scripts/keys_check.sh, scripts/litellm_provider_key.sh): the verdict of one key and the one
# request that carries a key, held in key_value, as a bearer token. The caller sets read_timeout_seconds.

# The verdict of one key: outcome is ok, red, unchecked or unproven; reason says why, without a value.
outcome=
reason=
verdict() {
  outcome="$1"
  reason="${2:-}"
}

# ask_with_bearer <url> [curl option...]: sends key_value as a bearer token to url within the read bound, the value only
# on curl's standard input; the options fix the protocol. Prints curl's output, then a line that holds the HTTP code.
ask_with_bearer() {
  local url="$1"
  shift
  printf 'Authorization: Bearer %s\n' "$key_value" |
    timeout --foreground "$read_timeout_seconds" curl --silent "$@" --header @- --write-out $'\n%{http_code}' "$url" 2>/dev/null
}
