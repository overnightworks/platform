#!/usr/bin/env bash
# Spec: OPS-104: every exit ends the port-forward and removes the temporary files.
# Drive scripts/keys_check.sh and send HUP, INT or TERM to the script while its port-forward runs, once while a LiteLLM
# that does not answer is asked and once as the page's temporary file is made: it ends with the signal's status, no
# port-forward and no temporary file is left, and no key and no answer is printed.
# Usage: tests/keys/a_signal_during_the_port_forward_leaves_no_forward_and_no_temporary_file.sh
# shellcheck source=world.sh
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"
# shellcheck source=../litellm/own_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/../litellm/own_session.sh"

# run_in_session: starts the script in a session of its own, in the background, and sets run to its pid.
run_in_session() {
  "${in_own_session[@]}" "${command[@]}" >"$world/output" 2>"$world/errors" &
  run=$!
}

# expect_nothing_left_after <signal> <case>: the run ends with the signal's status and leaves no port-forward, process or
# temporary file.
expect_nothing_left_after() {
  run_status=0
  wait "$run" || run_status=$?
  read_run
  echo "$2"
  expect_exit "${signal_status[$1]}"
  no_forward_is_left
  wait_for_session "$run" || fail "$2: a process of the run was left"
  [ -z "$(ls -A "$world/tmp")" ] || fail "$2: a temporary file is left: $(ls -A "$world/tmp")"
  [ -z "$(find "$(dirname "$page_file")" -name 'keys.html.*' 2>/dev/null)" ] || fail "$2: a temporary page is left"
}

for signal in HUP INT TERM; do
  fresh_world
  litellm_does_not_answer anthropic hang
  # The script meets the signal once its curl ends, which the read bound does.
  read_timeout_seconds=3 keys_check_command
  run_in_session
  wait_for_file "$state/received/anthropic.stdin" "$run" || fail "$signal: the run did not ask LiteLLM: $(<"$world/errors")"
  [ -s "$state/forward.pids" ] || fail "$signal: no port-forward ran when the signal was sent"
  kill "-$signal" "$run"
  expect_nothing_left_after "$signal" "$signal while LiteLLM is asked"
done

# mktemp runs for real; once it has made the page's temporary file, it sends the signal of the case to the script, which
# leads the session, before the script has read the file's name.
cat >"$fake_bin/mktemp" <<'FAKE'
#!/usr/bin/env bash
/usr/bin/mktemp "$@" || exit
if [ "${1-}" = "$PAGE_FILE.XXXXXX" ]; then
  : >"$STATE/signalled"
  kill "-$(<"$STATE/page.signal")" "$(($(ps -o sid= -p "$$")))"
fi
FAKE
chmod +x "$fake_bin/mktemp"

for signal in HUP INT TERM; do
  fresh_world
  echo "$signal" >"$state/page.signal"
  keys_check_command
  run_in_session
  expect_nothing_left_after "$signal" "$signal as the page's temporary file is made"
  [ -e "$state/signalled" ] || fail "$signal: no temporary page was made"
done
