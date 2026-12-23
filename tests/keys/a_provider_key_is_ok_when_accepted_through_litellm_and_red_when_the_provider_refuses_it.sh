#!/usr/bin/env bash
# Spec: OPS-100, OPS-101: a provider key LiteLLM holds is judged by the provider's answer through LiteLLM.
# Drive scripts/keys_check.sh with a LiteLLM that answers both model lists, and with one that relays Anthropic's or
# OpenAI's refusal of its key: an accepted key is ok, a refused one is red and opens one step with its row's paste while
# the other stays ok, the master key reaches curl on its stdin only, and the one port-forward of the run ends with it.
# Usage: tests/keys/a_provider_key_is_ok_when_accepted_through_litellm_and_red_when_the_provider_refuses_it.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

declare -A issuer=([anthropic]=Anthropic [openai]=OpenAI) other=([anthropic]=openai [openai]=anthropic)
declare -A refusal=(
  [anthropic]="{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key $planted_answer\"}}"
  [openai]="{\"error\":{\"message\":\"Incorrect API key provided: $planted_answer\",\"type\":\"invalid_request_error\",\"code\":\"invalid_api_key\"}}")

fresh_world
run_keys_check
echo "both accepted"
expect_exit 0
for provider in anthropic openai; do
  expect_line "keys:check: litellm-$provider-key ok"
  expect_master_reached "$provider"
done
expect_no_aco_call
[ "$(grep -c ' port-forward ' "$state/records/kubectl.argv")" = 1 ] || fail "not one port-forward: $(<"$state/records/kubectl.argv")"
no_forward_is_left

for provider in anthropic openai; do
  fresh_world
  key_under_test="litellm-$provider-key"
  litellm_says "$provider" 401 "${refusal[$provider]}"
  run_keys_check
  echo "$provider refused"
  expect_exit 0
  expect_line "keys:check: $key_under_test red: ${issuer[$provider]} refuses the key LiteLLM holds"
  expect_line "keys:check: $key_under_test item opened"
  expect_line "keys:check: litellm-${other[$provider]}-key ok"
  expect_step_of_the_row "refuses the key LiteLLM holds"
  no_forward_is_left
done
