#!/usr/bin/env bash
# Spec: OPS-102, OPS-103: a password that only its presence can show.
# Drive scripts/keys_check.sh with a mail Secret that holds its password, one whose entry is empty or missing and one that
# kubectl cannot read: present is not proven, with exit 0 and no step; empty or missing is red and opens one step; the
# unreadable Secret is not checked, with exit 1 and no step; nothing is sent in any of them.
# Usage: tests/keys/the_mail_password_is_not_proven_while_present_and_red_when_missing.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

key_under_test=alertmanager-mail-password
secret="$(row_value secret_namespace)/$(row_value secret_name)"

fresh_world
run_keys_check
expect_exit 0
expect_row_output "not proven: present only"
expect_calls kubectl
expect_no_aco_call

fresh_world
mail_secret_says empty
run_keys_check
expect_exit 0
expect_line "keys:check: $key_under_test red: the Secret $secret holds no $(row_value secret_key)"
expect_step_of_the_row "holds no $(row_value secret_key)"
expect_calls kubectl "gh issue list" "aco mcp"

fresh_world
mail_secret_fails
run_keys_check
expect_exit 1
expect_row_output "not checked: kubectl could not read the Secret $secret"
expect_calls kubectl
expect_no_aco_call
