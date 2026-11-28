# shellcheck shell=bash
# shellcheck disable=SC2154 # app_key, model and gateway_port belong to the sourcing cell.
# Sourced by the k3d cells that call LiteLLM's chat route as an end user with the master key's help: the caller sets
# app_key (a key made with allow_client_mock_response), model and gateway_port (the port-forward to LiteLLM).

# call_probe <fingerprint>: sets call_http to the status of a mocked completion by the end user with the app key and
# call_cause to end-user-limit when the refusal is LiteLLM's budget_exceeded error for an end user, else other. The reply
# is read for its type and the start of its message and never printed, since the message names the end user.
call_probe() {
  local result body
  result="$(printf 'header = "Authorization: Bearer %s"\n' "$app_key" |
    curl --silent --max-time 30 --config - --write-out '\n%{http_code}' \
      --header 'Content-Type: application/json' --data "$(MODEL="$model" FP="$1" yq --null-input --output-format json --indent 0 \
      '{"model": strenv(MODEL), "messages": [{"role": "user", "content": "probe"}], "user": strenv(FP), "mock_response": "ok"}')" \
      "http://127.0.0.1:$gateway_port/v1/chat/completions")"
  call_http="${result##*$'\n'}"
  body="${result%$'\n'*}"
  call_cause="$(jq --raw-output 'if .error.type == "budget_exceeded" and (.error.message | startswith("ExceededBudget: End User=")) then "end-user-limit" else "other" end' <<<"$body" 2>/dev/null)" ||
    call_cause=other
}
# refused_by_end_user_limit <fingerprint>: whether a call is refused and the refusal comes from the end user's own budget.
refused_by_end_user_limit() { call_probe "$1"; [ "$call_http" != 200 ] && [ "$call_cause" = end-user-limit ]; }
# admitted <fingerprint>: whether a call passes.
admitted() { call_probe "$1"; [ "$call_http" = 200 ]; }
