#!/usr/bin/env bash
# Spec: OPS-93: the deploy key through its consumer.
# Drive scripts/keys_check.sh against a Ready GitRepository: the deploy key is "ok", the exit is 0, the board is not read,
# no step is written, kubectl reads the GitRepository and no Secret of it, and the page says where the key is held.
# Usage: tests/keys/ready_platform_secrets_source_is_ok_and_reads_no_secret.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=platform-secrets-deploy-key
fresh_world
run_keys_check
expect_exit 0
expect_row_output ok
expect_calls kubectl
expect_no_aco_call
! grep -qF -- "--namespace $(row_value source_namespace) get secret " "$state/records/kubectl.argv" ||
  fail "a Secret of the GitRepository's namespace was read: $(<"$state/records/kubectl.argv")"
grep -qF -- "GitRepository $(row_value source_namespace)/$(row_value source_name)" "$page_file" || fail "the page lacks where the key is held"
