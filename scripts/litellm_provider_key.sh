# shellcheck shell=bash
# Sourced by scripts/keys_check.sh and by the cluster cell that drives it: the request that proves a provider key LiteLLM
# holds, and its judgement. LiteLLM's pass-through adds the provider key itself, so the request carries only LiteLLM's
# master key, which key_value holds, to LiteLLM's Service forwarded to this machine's loopback, and asks for the
# provider's model list, which costs no tokens. The caller sets read_timeout_seconds.
# shellcheck source=key_request.sh
source "$(dirname "${BASH_SOURCE[0]}")/key_request.sh"

# ask_litellm_for_models <anthropic|openai> <forwarded port>: prints the answer's body, then a line that holds the HTTP
# code. An inherited proxy setting never receives the master key.
ask_litellm_for_models() {
  local -a version_header=()
  [ "$1" != anthropic ] || version_header=(--header 'anthropic-version: 2023-06-01')
  ask_with_bearer "http://127.0.0.1:$2/$1/v1/models" --proto =http --noproxy '*' "${version_header[@]}"
}

# judge_litellm_answer <anthropic|openai> <answer of ask_litellm_for_models>: red only on the provider's own refusal of
# its key, which LiteLLM relays; LiteLLM's own 401, of a wrong master key, has another shape.
judge_litellm_answer() {
  local http_code="${2##*$'\n'}" body="${2%$'\n'*}" issuer refusal
  case "$1" in
    anthropic)
      issuer=Anthropic
      refusal='.type == "error" and .error.type == "authentication_error"' ;;
    openai)
      issuer=OpenAI
      refusal='.error.code == "invalid_api_key"' ;;
  esac
  if [ "$http_code" = 200 ]; then
    verdict ok
  elif [ "$http_code" = 401 ] && [ "$(yq -p json -oy "$refusal" <<<"$body" 2>/dev/null)" = true ]; then
    verdict red "$issuer refuses the key LiteLLM holds"
  else
    verdict unchecked "LiteLLM answered HTTP $http_code"
  fi
}
