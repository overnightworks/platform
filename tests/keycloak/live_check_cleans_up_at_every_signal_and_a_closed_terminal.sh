#!/usr/bin/env bash
# Spec: OPS-20, OPS-72, OPS-106, OPS-107, OPS-108.
# Drive `mise run live:check hopin` against the fakes of live_check_fakes.sh in a session or a terminal of its own, for
# the ways it ends short of SIGKILL: HUP, INT and TERM to its process group once and twice, at named calls of the run and
# of its cleanup, a typed Ctrl-C once and twice, a closed terminal and a call that hangs and ignores TERM. Each time the
# person ends disabled with no credential, session or cookie jar, or the run names what may remain, and the run says what
# it does. The twice-signalled, typed and closed cases run under uutils' timeout and under GNU's. A copy of the script
# whose calls share the command's process group loses a step of the cleanup, and one that writes the password in a pipe
# leaves the credential.
# Usage: mise exec -- tests/keycloak/live_check_cleans_up_at_every_signal_and_a_closed_terminal.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=live_check_fakes.sh
source "$repository_root/tests/keycloak/live_check_fakes.sh"

run_pid=""
# stop_all: ends what a failed case leaves of its run, then the fakes and their files.
stop_all() {
  [ -z "$run_pid" ] || end_session "$run_pid"
  end_the_fakes
}
trap stop_all EXIT

# The PC and CI have both: uutils' as timeout, GNU's as gnutimeout.
gnu_timeout="$(command -v gnutimeout)" || fail "gnutimeout is missing"
uutils_version="$(timeout --version)" gnu_version="$("$gnu_timeout" --version)"
echo "timeout: ${uutils_version%%$'\n'*}; gnutimeout: ${gnu_version%%$'\n'*}"
[[ "$uutils_version" == *uutils* ]] || fail "timeout is not uutils'"
[[ "$gnu_version" == *GNU* ]] || fail "gnutimeout is not GNU's"
gnu_path="$work_directory/gnu-timeout"
mkdir "$gnu_path"
ln -s "$gnu_timeout" "$gnu_path/timeout"
[ "$(PATH="$gnu_path:$PATH" mise exec -- sh -c 'command -v timeout')" = "$gnu_path/timeout" ] ||
  fail "a run cannot be given GNU's timeout"
# Per timeout the run finds: what stands before PATH.
timeouts=("" "$gnu_path:")

command=(mise run live:check "$checked_app")
# signalled_run <case> <environment assignment>...: the command in a session of its own, which a fake signals; sets status
# once no process of the session is left.
signalled_run() {
  local name="$1"
  shift
  set_run_environment "$name"
  (cd "$repository_root" && exec env "${run_environment[@]}" "$@" "${in_own_session[@]}" "${command[@]}") \
    >"$output_file" 2>&1 &
  run_pid=$!
  until [ -n "$(pgrep --session "$run_pid")" ] || ! kill -0 "$run_pid" 2>/dev/null; do sleep 0.01; done
  wait_for_session "$run_pid" || refuse "$name: the run did not end"
  status=0
  wait "$run_pid" || status=$?
  run_pid=""
}
# terminal_run <case> <in_terminal action> <environment assignment>...: the command in a terminal of its own, which gets
# the action once a fake marked its event; sets status.
terminal_run() {
  local name="$1" action="$2"
  shift 2
  set_run_environment "$name"
  status=0
  in_terminal "$action" "$state/marked" "$output_file" env "${run_environment[@]}" "$@" \
    mise --cd "$repository_root" run live:check "$checked_app" || status=$?
  # The terminal ends its lines with a carriage return and echoes the Ctrl-C before the words.
  sed -i 's/\r$//; s/\^C//g' "$output_file"
  [ -e "$state/marked" ] || refuse "$name: no call was marked"
}

interrupted_signing='live:check: interrupted; signing the person out and disabling it'
said() { grep -qxF -- "$2" "$output_file" || refuse "$1: the output lacks '$2'"; }
nothing_left_unsaid() { ! grep -q 'may remain' "$output_file" || refuse "$1: the run names a leftover"; }
# signalled_at <case> <event>...: the fakes sent the signal at each event, so the case drove what it names.
signalled_at() {
  local name="$1" event
  shift
  for event in "$@"; do
    [ -e "$state/signalled-$event" ] || refuse "$name: no signal at $event: $(paste -sd'|' "$state/log")"
  done
}
# ends_clean <case>: disabled with no credential, session or jar, and the password nowhere but on stdin.
ends_clean() {
  left_clean "$1"
  kept_secret "$1"
}
# mise answers 130 after an INT whatever the script returns; after HUP and TERM the script's own status arrives.
declare -A red_status=([HUP]=1 [INT]=130 [TERM]=1) green_status=([HUP]=0 [INT]=130 [TERM]=0)

for signal in INT HUP TERM; do
  case_name="before-the-enable-$signal"
  prepare_case "$case_name"
  signalled_run "$case_name" FAKE_SIGNAL="$signal" FAKE_SIGNAL_AT=deployment-read
  signalled_at "$case_name" deployment-read
  expect_result "$case_name" "${red_status[$signal]}" red
  said "$case_name" 'live:check: interrupted'
  no_event 'write\|brute-force\|password-set\|keycloak-logout\|credential-deleted' ||
    refuse "$case_name: a write was made: $(paste -sd'|' "$state/log")"
  ends_clean "$case_name"
done
echo "HUP, INT and TERM before the enable end red as interrupted, with no write"

prepare_case late-password
signalled_run late-password FAKE_SIGNAL=HUP FAKE_SIGNAL_AT=password-write FAKE_PASSWORD_LANDS=late
signalled_at late-password password-write
expect_result late-password 1 red
said late-password "$interrupted_signing"
ends_clean late-password
echo "a HUP at the start of the password write lets the write finish before the cleanup, which deletes the credential"

for timeout_path in "${timeouts[@]}"; do
  for signal in HUP INT TERM; do
    case_name="twice-signed-in-$signal-${timeout_path:+gnu}"
    prepare_case "$case_name"
    signalled_run "$case_name" PATH="$timeout_path$PATH" FAKE_SIGNAL="$signal" FAKE_SIGNAL_AT="back-channel keycloak-logout"
    signalled_at "$case_name" back-channel keycloak-logout
    expect_result "$case_name" "${red_status[$signal]}" red
    said "$case_name" "$interrupted_signing"
    nothing_left_unsaid "$case_name"
    cleanup_order "$case_name"
    ends_clean "$case_name"
  done
done
echo "under both timeouts, HUP, INT and TERM while signed in and again in the cleanup end with the person signed out and disabled"

for signal in HUP INT TERM; do
  case_name="in-the-cleanup-$signal"
  prepare_case "$case_name"
  signalled_run "$case_name" FAKE_SIGNAL="$signal" FAKE_SIGNAL_AT="logout disable"
  signalled_at "$case_name" logout disable
  expect_result "$case_name" "${green_status[$signal]}" green
  ! grep -q interrupted "$output_file" || refuse "$case_name: a green run says it was interrupted"
  nothing_left_unsaid "$case_name"
  cleanup_order "$case_name"
  ends_clean "$case_name"
done
echo "HUP, INT and TERM at the cleanup's sign-out and at its disable after a green sign-in lose no step and leave the green line alone"

for timeout_path in "${timeouts[@]}"; do
  for action in interrupt interrupt-double; do
    case_name="typed-$action-${timeout_path:+gnu}"
    prepare_case "$case_name"
    # After a second Ctrl-C the prompt is back while the cleanup runs on: its disable waits for that.
    awaits_the_prompt=false
    [ "$action" = interrupt ] || awaits_the_prompt=true
    terminal_run "$case_name" "$action" PATH="$timeout_path$PATH" FAKE_MARK_AT=password-write \
      FAKE_DISABLE_AWAITS_THE_PROMPT="$awaits_the_prompt"
    [ "$status" = 130 ] || refuse "$case_name: exit $status, not 130"
    if [ "$action" = interrupt ]; then
      said "$case_name" "$interrupted_signing"
      expect_result "$case_name" 130 red
    fi
    ends_clean "$case_name"
  done
  for event in password-write keycloak-logout; do
    case_name="closed-at-$event-${timeout_path:+gnu}"
    prepare_case "$case_name"
    terminal_run "$case_name" close PATH="$timeout_path$PATH" FAKE_MARK_AT="$event"
    ends_clean "$case_name"
  done
done
echo "under both timeouts, a typed Ctrl-C once and twice and a terminal closed after the password or in the cleanup end with the person signed out and disabled"

call_seconds="$(sed -n 's/^call_seconds=//p' "$repository_root/scripts/live_check.sh")"
prepare_case enable-hangs
run_command enable-hangs FAKE_ENABLE_HANGS=$((3 * call_seconds))
lasted=$(($(tail -n 1 "$state/enable-alive") - $(head -n 1 "$state/enable-alive")))
# The fake starts after the call's limit does, so the second more is for a loaded runner's late wake.
[ "$lasted" -le $(((call_seconds + 1) * 1000000)) ] ||
  refuse "enable-hangs: the call lasted $lasted microseconds, more than $call_seconds seconds"
expect_result enable-hangs 1 red
grep -q 'the person could not be enabled' "$output_file" || refuse "enable-hangs: the run names not the enable"
ends_clean enable-hangs
echo "an enable that hangs and ignores TERM is ended within a call's seconds, and the person is disabled"

prepare_case interrupted-credential-stays
signalled_run interrupted-credential-stays FAKE_SIGNAL=INT FAKE_SIGNAL_AT=back-channel FAKE_FAIL=delete-credential
signalled_at interrupted-credential-stays back-channel
expect_result interrupted-credential-stays 130 red
grep -q "may remain: .*the person's password credential" "$output_file" ||
  refuse "interrupted-credential-stays: the output names no credential"
left_clean interrupted-credential-stays credential
kept_secret interrupted-credential-stays
echo "a Ctrl-C with a credential that cannot be deleted disables the person and names the credential"

prepare_case redirected-call
signalled_run redirected-call FAKE_SIGNAL=HUP FAKE_SIGNAL_AT=brute-force
signalled_at redirected-call brute-force
expect_result redirected-call 1 red
said redirected-call "$interrupted_signing"
ends_clean redirected-call
echo "a signal while a call's stdout is redirected still ends with the result line"

# ----------------------------------------------------------------------------------------------------------- mutants
mutant_scripts="$work_directory/mutant-scripts"
cp -r "$repository_root/scripts" "$mutant_scripts"
command=("$mutant_scripts/live_check.sh" "$checked_app")

mutant "$repository_root/scripts/live_check.sh" "$mutant_scripts/live_check.sh" 's/timeout -k 1 /timeout --foreground -k 1 /'
prepare_case mutant-shared-group
signalled_run mutant-shared-group FAKE_SIGNAL=TERM FAKE_SIGNAL_AT="logout disable"
signalled_at mutant-shared-group logout disable
[ "$(<"$state/enabled")" = true ] ||
  refuse "with calls in the command's group a TERM at the disable loses nothing, so this cell proves nothing"
echo "the mutant whose calls share the command's process group loses the disable to a TERM"

mutant "$repository_root/scripts/live_check.sh" "$mutant_scripts/live_check.sh" \
  '/\/reset-password"/{N;s/^\(.*\) \\\n  < <(\(.*\)) ||$/\2 | \1 ||/}'
prepare_case mutant-password-pipe
signalled_run mutant-password-pipe FAKE_SIGNAL=HUP FAKE_SIGNAL_AT=password-write FAKE_PASSWORD_LANDS=late
signalled_at mutant-password-pipe password-write
[ -s "$state/credentials" ] ||
  refuse "with the password written in a pipe a HUP leaves no credential, so this cell proves nothing"
echo "the mutant that writes the password in a pipe leaves the credential at a HUP"
