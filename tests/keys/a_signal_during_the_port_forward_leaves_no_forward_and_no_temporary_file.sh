#!/usr/bin/env bash
# Spec: OPS-104: every exit ends the port-forward and removes the temporary files.
# Drive scripts/keys_check.sh with a LiteLLM that does not answer, and send HUP, INT or TERM to the script while its
# port-forward runs: it ends with the signal's status, no port-forward and no temporary file is left, and no key and no
# answer is printed.
# Usage: tests/keys/a_signal_during_the_port_forward_leaves_no_forward_and_no_temporary_file.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"
# shellcheck source=../litellm/own_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/../litellm/own_session.sh"

for signal in HUP INT TERM; do
  fresh_world
  litellm_does_not_answer anthropic hang
  # The script meets the signal once its curl ends, which the read bound does.
  read_timeout_seconds=3 keys_check_command
  "${in_own_session[@]}" "${command[@]}" >"$world/output" 2>"$world/errors" &
  run=$!
  wait_for_file "$state/received/anthropic.stdin" "$run" || fail "$signal: the run did not ask LiteLLM: $(<"$world/errors")"
  [ -s "$state/forward.pids" ] || fail "$signal: no port-forward ran when the signal was sent"
  kill "-$signal" "$run"
  run_status=0
  wait "$run" || run_status=$?
  read_run
  echo "$signal"
  expect_exit "${signal_status[$signal]}"
  no_forward_is_left
  wait_for_session "$run" || fail "$signal: a process of the run was left"
  [ -z "$(ls -A "$world/tmp")" ] || fail "$signal: a temporary file is left: $(ls -A "$world/tmp")"
  [ -z "$(find "$(dirname "$page_file")" -name 'keys.html.*' 2>/dev/null)" ] || fail "$signal: a temporary page is left"
done
