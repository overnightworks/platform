#!/usr/bin/env bash
# Spec: OPS-94: a deploy key that is red.
# Drive scripts/keys_check.sh against a GitRepository that is not Ready because GitHub refuses the key, or because Flux
# reports the reason AuthenticationFailed for a Secret that is missing or unusable: the deploy key is "red", one step with
# the row's fields is opened, the exit is 0 and the condition's message is nowhere.
# Usage: tests/keys/refused_or_unusable_deploy_key_is_red_and_opens_its_step.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=platform-secrets-deploy-key
marker=a-text-of-the-message
for scenario in refused unusable; do
  fresh_world
  case "$scenario" in
    refused)
      source_is False GitOperationFailed "failed to checkout and determine revision: unable to list remote for '$marker': ssh: handshake failed: ssh: unable to authenticate, attempted methods [none publickey], no supported methods remain"
      reason="GitHub refuses the deploy key" ;;
    unusable)
      source_is False AuthenticationFailed "failed to get secret '$marker': secrets not found"
      reason="Flux reports AuthenticationFailed for the deploy key's Secret" ;;
  esac
  run_keys_check
  echo "$scenario"
  expect_exit 0
  expect_line "keys:check: $(row_value name) red: $reason"
  expect_line "keys:check: $(row_value name) item opened"
  expect_step_of_the_row "$reason"
  ! grep -qF -- "$marker" "$world/output" "$world/errors" "$page_file" "$state/records/aco.stdin" || fail "$scenario: the message got out"
done
