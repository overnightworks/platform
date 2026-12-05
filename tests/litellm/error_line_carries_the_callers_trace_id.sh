#!/usr/bin/env bash
# Spec: PD-15, PD-16: through the front, a call that carries a W3C traceparent and that a provider fails
# leaves one or more JSON error lines on LiteLLM's standard output that hold the traceparent's trace id as `trace_id`,
# no field beyond those the same failure leaves without a traceparent, and nothing of the prompt; a call that
# succeeds leaves no line. A line without a traceparent holds a generated trace id, never the traceparent's. The spend log rows of
# the calls, which LiteLLM's page reads, hold nothing of the prompt. Prints names and outcomes, never a log line.
# Needs LITELLM_NAMESPACE, APP_NAMESPACE (a namespace the front admits), CLIENT_IMAGE, CLIENT_POD and RUNNER_TEMP.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=gateway_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/gateway_session.sh"

# The cell's calls name an end user of their own, whose row the cell awaits and deletes before the next cell counts the
# customers.
end_user="litellm-cells-$(openssl rand -hex 4)"
marker="prompt-$(openssl rand -hex 8)"
traceparent_of() { printf '00-%s-%s-01' "$1" "$(openssl rand -hex 8)"; }
succeeded_trace="$(openssl rand -hex 16)"
failed_trace="$(openssl rand -hex 16)"
litellm_log() { kubectl --namespace "$namespace" logs deployment/litellm; }
# json_lines_with <text>: the lines of LiteLLM's log that hold the text.
json_lines_with() { litellm_log | grep -F -- "$1" || true; }
# field_names <lines>: the sorted, unique field names of the JSON lines, without trace_id (every line holds one).
field_names() {
  local line
  while IFS= read -r line; do yq --input-format json '. | keys | .[]' <<<"$line"; done <<<"$1" |
    grep -vx trace_id | sort --unique
}
# spend_logs: the unfiltered spend log.
spend_logs() {
  curl --silent --show-error --fail-with-body --max-time 30 --header "Authorization: Bearer $master_key" \
    "http://127.0.0.1:$local_port/spend/logs"
}
# spend_rows_of_end_user: how many spend log rows the end user has; LiteLLM writes them, and the end user's row, in batches.
spend_rows_of_end_user() {
  spend_logs | USER_ID="$end_user" yq --input-format json '[.[] | select(.end_user == strenv(USER_ID))] | length'
}
# call_through_front <trace id or empty> <mock or empty>: one completion with the app key from the app namespace.
call_through_front() {
  local trace_header=()
  [ -z "$1" ] || trace_header=(--header "traceparent: $(traceparent_of "$1")")
  post "$front_url/v1/chat/completions" "$(completion "$2" "$marker")" "${authorized[@]}" "${trace_header[@]}"
}

mock="mocked-$(openssl rand -hex 8)"
call_through_front "$succeeded_trace" "$mock"
[ "$status" = 200 ] || fail "a mocked completion with a traceparent through the front got $status, not 200"
call_through_front "$failed_trace" ""
[ "$status" = 401 ] && grep -q authentication_error <<<"$answer" ||
  fail "a completion with the dummy provider key and a traceparent got $status, not the provider's refusal"
traced_lines=""
lines_arrived() { traced_lines="$(json_lines_with "$failed_trace")"; [ -n "$traced_lines" ]; }
until_true 60 "LiteLLM's log holds a line with the failed call's trace id" lines_arrived

line_count=0
while IFS= read -r line; do
  [ "$(TRACE="$failed_trace" yq --input-format json '.level == "ERROR" and .trace_id == strenv(TRACE)' <<<"$line")" = true ] ||
    fail "a line with the failed call's trace id is not a JSON ERROR line whose trace_id is that id"
  line_count=$((line_count + 1))
done <<<"$traced_lines"
echo "the failed call's trace id stands as trace_id in $line_count JSON ERROR line(s) of LiteLLM"

# The same failure without a traceparent shows which fields the line has anyway, and that its trace id is generated.
known_lines=$(litellm_log | wc -l)
call_through_front "" ""
[ "$status" = 401 ] || fail "a completion with the dummy provider key got $status, not the provider's refusal"
control_lines=""
control_arrived() {
  control_lines="$(litellm_log | tail -n "+$((known_lines + 1))" | grep -F '"level": "ERROR"' || true)"
  [ -n "$control_lines" ]
}
until_true 60 "LiteLLM's log holds an error line of the call without a traceparent" control_arrived
while IFS= read -r line; do
  [ "$(TRACE="$failed_trace" yq --input-format json '.trace_id != strenv(TRACE)' <<<"$line")" = true ] ||
    fail "an error line of the call without a traceparent holds the failed call's trace id"
done <<<"$control_lines"
extra_fields="$(comm -23 <(field_names "$traced_lines") <(field_names "$control_lines") | paste --serial --delimiters=,)"
[ -z "$extra_fields" ] ||
  fail "the lines of the call with a traceparent hold the fields [$extra_fields] beyond the call without one"
echo "the traceparent sets the trace id of the error line and adds no other field"

[ -z "$(json_lines_with "$succeeded_trace")" ] || fail "the call that succeeded left a line with its trace id"
echo "the call that succeeded left no line"
final_log="$(litellm_log)"
grep -qF -- "$marker" <<<"$final_log" && fail "a line of LiteLLM's log holds the prompt marker"
echo "no line of LiteLLM's log holds the prompt of the calls"

calls_logged() { [ "$(spend_rows_of_end_user)" -ge 3 ]; }
until_true 120 "LiteLLM's spend log holds a row for each of the cell's three calls" calls_logged
echo "LiteLLM has written the spend rows of the cell's calls"
spend_log="$(spend_logs)"
! grep -qF -- "$marker" <<<"$spend_log" || fail "a spend log row holds the prompt marker"
echo "no spend log row holds the prompt of the calls"

# LiteLLM writes the end user's row in a batch of its own, which can land after the spend rows, so the row is awaited
# before it is deleted: a row that appeared after the exit trap's delete would stay for the next cell to count.
end_user_row_exists() { admin "/customer/info?end_user_id=$end_user" >/dev/null 2>&1; }
until_true 120 "LiteLLM holds the cell's end user row" end_user_row_exists
admin /customer/delete "$(USER_ID="$end_user" yq --null-input --output-format json --indent 0 '{"user_ids": [strenv(USER_ID)]}')" >/dev/null
! end_user_row_exists || fail "the cell's end user row is still there after its deletion"
echo "LiteLLM wrote the cell's end user row, and the cell deleted it, so no end user row stays behind"
