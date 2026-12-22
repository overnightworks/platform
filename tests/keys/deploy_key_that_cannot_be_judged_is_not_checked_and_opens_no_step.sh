#!/usr/bin/env bash
# Spec: OPS-95, OPS-38: not checked.
# Drive scripts/keys_check.sh against a GitRepository that is not Ready for anything but the key (a timeout, DNS, the host
# key), one whose Ready condition is Unknown or missing, and a kubectl that fails or runs past the read bound: the deploy
# key is "not checked" with the reason's code and never the message, the exit is 1, and neither the board is read nor a
# step written.
# Usage: tests/keys/deploy_key_that_cannot_be_judged_is_not_checked_and_opens_no_step.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=platform-secrets-deploy-key
marker=a-text-of-the-message
checkout="failed to checkout and determine revision: unable to list remote for '$marker':"
for scenario in timeout dns host-key unknown no-condition no-status not-json kubectl-fails kubectl-hangs; do
  fresh_world
  source="$(row_value source_namespace)/$(row_value source_name)"
  unjudged="the GitRepository $source holds no Ready verdict"
  unread="kubectl could not read the GitRepository $source"
  reason="Flux reports GitOperationFailed"
  case "$scenario" in
    timeout) source_is False GitOperationFailed "$checkout context deadline exceeded" ;;
    dns) source_is False GitOperationFailed "$checkout dial tcp: lookup github.com: no such host" ;;
    host-key) source_is False GitOperationFailed "$checkout ssh: handshake failed: knownhosts: key mismatch" ;;
    unknown)
      source_is Unknown Progressing "$marker unable to authenticate"
      reason="$unjudged" ;;
    no-condition)
      source_says '{"status":{"conditions":[{"type":"Reconciling","status":"True"}]}}'
      reason="$unjudged" ;;
    no-status)
      source_says '{}'
      reason="$unjudged" ;;
    not-json)
      source_says '<html>gateway</html>'
      reason="$unjudged" ;;
    kubectl-fails)
      source_does_not_answer fail
      reason="$unread" ;;
    kubectl-hangs)
      source_does_not_answer hang
      reason="$unread" ;;
  esac
  read_timeout_seconds=1 run_keys_check
  echo "$scenario"
  expect_exit 1
  expect_row_output "not checked: $reason"
  expect_calls kubectl
  expect_no_aco_call
  ! grep -qF -- "$marker" "$world/output" "$world/errors" "$page_file" || fail "$scenario: the message got out"
done
