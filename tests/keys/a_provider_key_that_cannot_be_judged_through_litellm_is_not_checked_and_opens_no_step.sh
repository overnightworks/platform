#!/usr/bin/env bash
# Spec: OPS-101: whatever is no acceptance and no refusal by the provider is not checked.
# Drive scripts/keys_check.sh with LiteLLM's own 401, OpenAI's 401 with another code, every other status, an answer that
# is no JSON, a curl that fails or hangs, a master key that cannot be read or used and a port-forward that fails: the row
# is not checked with the status only, the run exits 1, no step is written and no port-forward is left.
# Usage: tests/keys/a_provider_key_that_cannot_be_judged_through_litellm_is_not_checked_and_opens_no_step.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

litellms_refusal="{\"error\":{\"message\":\"Authentication Error $planted_answer\",\"type\":\"token_not_found_in_db\",\"param\":\"key\",\"code\":\"401\"}}"
anthropic_shape="{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"$planted_answer\"}}"
openai_shape="{\"error\":{\"message\":\"$planted_answer\",\"code\":\"invalid_api_key\"}}"
no_master_key="the Secret $(row_value_of litellm-anthropic-key secret_namespace)/$(row_value_of litellm-anthropic-key secret_name) holds no usable master key"

# expect_not_checked <provider> <reason>: runs the check and expects the provider's row not checked for the reason.
expect_not_checked() {
  run_keys_check
  expect_exit 1
  expect_line "keys:check: litellm-$1-key not checked: $2"
  expect_no_aco_call
  no_forward_is_left
}

for provider in anthropic openai; do
  fresh_world
  litellm_says "$provider" 401 "$litellms_refusal"
  echo "$provider: LiteLLM's own 401"
  expect_not_checked "$provider" "LiteLLM answered HTTP 401"
  for code in 400 402 403 429 500 503; do
    fresh_world
    if [ "$provider" = anthropic ]; then litellm_says anthropic "$code" "$anthropic_shape"; else litellm_says openai "$code" "$openai_shape"; fi
    echo "$provider: HTTP $code"
    expect_not_checked "$provider" "LiteLLM answered HTTP $code"
  done
  fresh_world
  litellm_says "$provider" 401 "<html>$planted_answer</html>"
  echo "$provider: a 401 that is no JSON"
  expect_not_checked "$provider" "LiteLLM answered HTTP 401"
  for failure in fail hang; do
    fresh_world
    litellm_does_not_answer "$provider" "$failure"
    echo "$provider: curl $failure"
    read_timeout_seconds=1 expect_not_checked "$provider" "LiteLLM did not answer"
  done
done

fresh_world
litellm_says openai 401 "{\"error\":{\"message\":\"$planted_answer\",\"code\":\"insufficient_permissions\"}}"
echo "OpenAI's 401 with another code"
expect_not_checked openai "LiteLLM answered HTTP 401"

fresh_world
master_key_secret_fails
echo "the master key's Secret is unreadable"
expect_not_checked anthropic "kubectl could not read the Secret $(row_value_of litellm-anthropic-key secret_namespace)/$(row_value_of litellm-anthropic-key secret_name)"
for master in "" "two"$'\n'"lines" "a space"; do
  fresh_world
  printf '%s' "$master" | base64 --wrap=0 >"$state/master.data"
  echo "the master key is '${master//$'\n'/\\n}'"
  expect_not_checked anthropic "$no_master_key"
  [ "$(grep -c '^curl$' "$state/calls")" = 2 ] || fail "curl asked LiteLLM without a master key: $(<"$state/calls")"
done

fresh_world
forward_fails
echo "the port-forward fails"
expect_not_checked anthropic "no port-forward to LiteLLM's Service"
expect_line "keys:check: litellm-openai-key not checked: no port-forward to LiteLLM's Service"
