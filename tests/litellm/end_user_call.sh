# shellcheck shell=bash
# Sourced by the cells that call LiteLLM's chat route as an end user: the caller sets model, and for call_probe also
# app_key (a key made with allow_client_mock_response) and gateway_port (the port-forward to LiteLLM).

# mocked_completion <fingerprint>: prints the body of a completion of model by the end user, which LiteLLM answers itself.
mocked_completion() {
  MODEL="$model" FP="$1" yq --null-input --output-format json --indent 0 \
    '{"model": strenv(MODEL), "messages": [{"role": "user", "content": "probe"}], "user": strenv(FP), "mock_response": "ok"}'
}
# judge_call <status> <reply>: sets call_http to the status and call_cause to end-user-limit when the refusal is
# LiteLLM's budget_exceeded error for an end user, else other. The reply is read for its type and the start of its
# message and never printed, since the message names the end user.
judge_call() {
  call_http="$1"
  call_cause="$(jq --raw-output 'if .error.type == "budget_exceeded" and (.error.message | startswith("ExceededBudget: End User=")) then "end-user-limit" else "other" end' <<<"$2" 2>/dev/null)" ||
    call_cause=other
}
# call_probe <fingerprint>: judges a mocked completion by the end user with the app key.
call_probe() {
  local result
  result="$(printf 'header = "Authorization: Bearer %s"\n' "$app_key" |
    curl --silent --max-time 30 --config - --write-out '\n%{http_code}' \
      --header 'Content-Type: application/json' --data "$(mocked_completion "$1")" \
      "http://127.0.0.1:$gateway_port/v1/chat/completions")"
  judge_call "${result##*$'\n'}" "${result%$'\n'*}"
}
# refused_by_end_user_limit <fingerprint>: whether a call is refused and the refusal comes from the end user's own budget.
refused_by_end_user_limit() { call_probe "$1"; [ "$call_http" != 200 ] && [ "$call_cause" = end-user-limit ]; }
# admitted <fingerprint>: whether a call passes.
admitted() { call_probe "$1"; [ "$call_http" = 200 ]; }
