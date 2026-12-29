#!/usr/bin/env bash
# Spec: OPS-25, OPS-105, OPS-110, OPS-111, OPS-121, OPS-122.
# Drive `mise run live:check <app> --tier journeys --checkout <dir>` against the fakes of tests/keycloak/live_check_fakes.sh
# (kubectl, curl, probe-run, ps and the app's own mise) and a real temporary git repository as the
# checkout, for what the live stack cannot arrange: that the app's command gets the origin and a 0600 storage state of
# the app's own cookies at every host of its client, never a Keycloak cookie or the password, in a minimal environment with no lock descriptor,
# no descriptor of the command's output and no output of its own in the command's; that on every exit the command can trap the drive's group is stopped before the file is
# deleted and the handed-over session is signed out and read back with the very cookies handed over, a second host's after Keycloak's back-channel; that exit 0, 1 and
# 3 of the app are green, red and skipped and each status of the gate is mapped; that a HUP, INT or TERM reaches the gate once;
# that what a run killed untrapped left is cleaned up by the next run of any app; and that a checkout outside the app's
# repository, no work tree and one without the task are refused with no write, and are never changed; and that the longest
# cleanup makes as many calls as the limit counts.
# Usage: mise exec -- tests/live-check/journeys_get_the_apps_cookies_in_a_file_deleted_on_every_exit.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=../keycloak/live_check_fakes.sh
source "$repository_root/tests/keycloak/live_check_fakes.sh"

call_seconds="$(sed -n 's/^call_seconds=//p' "$repository_root/scripts/live_check.sh")"
drive_stop_seconds="$(sed -n 's/^drive_stop_seconds=//p' "$repository_root/scripts/live_check_journeys.sh")"
read -r cleanup_calls cleanup_seconds < <(call_seconds="$call_seconds" bash -c 'source "$1"; echo "$cleanup_calls $cleanup_seconds"' _ \
  "$repository_root/scripts/live_check_journeys.sh")
gate_bound_seconds=1830

# make_checkout <name> <repository> [tasks]: a git work tree whose origin (checkout_origin, else the https form) names the
# GitHub repository and whose mise.toml declares live:journeys unless tasks is none; sets checkout.
make_checkout() {
  checkout="$work_directory/checkout-$1"
  mkdir "$checkout"
  git -C "$checkout" init --quiet
  git -C "$checkout" remote add origin "${checkout_origin:-https://github.com/$2.git}"
  if [ "${3:-}" != none ]; then
    printf '[tasks."live:journeys"]\nrun = "true"\n' >"$checkout/mise.toml"
  else
    printf '[tools]\n' >"$checkout/mise.toml"
  fi
  git -C "$checkout" add mise.toml
}
# fingerprint <directory>: every path, mode and content of the tree, its git state included.
fingerprint() { (cd "$1" && { find . -printf '%p %m\n' | sort; find . -type f -exec sha256sum {} + | sort; }) | sha256sum; }
# prepare_checked_out_case <name> <drive mode> [person's state]: a case for the journeys tier of checked_app on the
# checkout already set. A case whose run never reaches the drive names any mode.
prepare_checked_out_case() {
  local name="$1" mode="$2"
  prepare_case "$name" ${3:+"$3"}
  echo "$mode" >"$state/drive-mode"
  live_check_arguments=(--tier journeys --checkout "$checkout")
  checkout_before="$(fingerprint "$checkout")"
}
# prepare_journeys_case <name> <drive mode> [person's state]: that case with a fresh checkout of the app's repository.
prepare_journeys_case() {
  make_checkout "$1" "overnightworks/$checked_app"
  prepare_checked_out_case "$@"
}
# journeys_run <name> <drive mode> [environment assignment]...: runs that case; sets status.
journeys_run() {
  local name="$1" mode="$2"
  shift 2
  prepare_journeys_case "$name" "$mode"
  run_command "$name" "$@"
  live_check_arguments=()
}
checkout_unchanged() { [ "$(fingerprint "$checkout")" = "$checkout_before" ] || refuse "$1: the checkout changed"; }
# record_line <key>: the drive's record of what it received.
record_line() { sed -n "s/^$1 //p" "$state/drive-record"; }
# leave_handed_over_run <app>: what a run killed during its drive leaves: the person enabled with a credential and
# sessions, the app's jar with its marker and the storage state.
leave_handed_over_run() {
  local left_app="$1" directory
  prepare_case "$2" enabled
  directory="$runtime/live-check"
  mkdir -m 700 "$directory"
  printf '#HttpOnly_%s\tFALSE\t/\tTRUE\t0\tsession\t%s\n' "$(app_host "$left_app")" "$cookie_value" >"$directory/cookies-$left_app"
  : >"$directory/handed-over-$left_app"
  echo '{"cookies": [], "origins": []}' >"$directory/storage-state-$left_app.json"
  touch "$state/session-$left_app"
}
# stopped_before_deleting <case>: the drive's group was stopped while the storage state still stood.
stopped_before_deleting() { in_order "$1" 'drive: stopped file=present'; }

checked_app=hopin

# --------------------------------------------------------------------------------------------- what the drive receives
journeys_run green exit:0
expect_result green 0 green
kept_secret green
left_clean green
checkout_unchanged green
origin="$(awk -v wanted="$checked_app" '$1 == wanted { print $3 }' "$apps_file")"
host="$(app_host "$checked_app")"
[ "$(record_line origin)" = "$origin" ] || refuse "green: the drive got origin '$(record_line origin)', not $origin"
[ "$(record_line checkout)" = "$(realpath "$checkout")" ] || refuse "green: the drive ran in another checkout"
[ "$(record_line mode)" = 600 ] || refuse "green: the storage state is mode $(record_line mode), not 600"
[ "$(record_line cookies)" = "session,$host,/,-1,true,true,Lax theme,$host,/,4102444800,false,false,Lax" ] ||
  refuse "green: the storage state holds '$(record_line cookies)'"
[ "$(record_line origins)" = 0 ] || refuse "green: the storage state names origins"
[ "$(record_line jar)" = "#HttpOnly_$host $host" ] || refuse "green: the jar holds '$(record_line jar)' during the drive"
[ "$(record_line environment)" = "HOME LANG PATH" ] || refuse "green: the drive's environment is '$(record_line environment)'"
[ "$(record_line path)" = /usr/bin:/bin ] || refuse "green: the drive's PATH is '$(record_line path)'"
! grep -q '^lock inherited' "$state/drive-record" || refuse "green: the drive inherited the lock descriptor"
! grep -qxF "holds $(readlink -f "$output_file")" "$state/drive-record" ||
  refuse "green: the drive holds a descriptor of the command's output"
! grep -q 'the drive printed this' "$output_file" || refuse "green: the drive's output reached the command's"
grep -q 'account=204 journeys=0 sign-out=200 account-after=401' "$output_file" || refuse "green: the result line holds not the codes"
in_order green 'write enabled=true' 'drive: started' 'drive: stopped' 'curl: logout' 'keycloak-logout' \
  'write enabled=false'
stopped_before_deleting green
grep -q 'curl: logout read-only' "$state/log" || refuse "green: the handed-over jar was rewritten by the sign-out"
[ "$(grep -c '^probe-run: ' "$state/log")" = 1 ] || refuse "green: not exactly one call of the gate: $(paste -sd'|' "$state/log")"
gate_line="$(grep '^probe-run: ' "$state/log")"
[[ "$gate_line" =~ ^probe-run:\ -k\ ([0-9]+)\ ([0-9]+)\  ]] || refuse "green: the gate is not called as probe-run -k K CAP: $gate_line"
gate_kill="${BASH_REMATCH[1]}" gate_cap="${BASH_REMATCH[2]}"
[ $((gate_kill + gate_cap)) -le "$gate_bound_seconds" ] || refuse "green: K $gate_kill and CAP $gate_cap pass probe-run's bound of $gate_bound_seconds"
[ "$gate_kill" -ge $((call_seconds + cleanup_seconds)) ] ||
  refuse "green: K $gate_kill is below the call under way, $call_seconds seconds, and the cleanup's $cleanup_seconds"
[ "$cleanup_seconds" -gt "$drive_stop_seconds" ] || refuse "green: the cleanup's $cleanup_seconds seconds do not cover the drive's stop of $drive_stop_seconds"
echo "a green journeys run hands the app its origin and a 0600 storage state of its own cookies in a minimal environment, stops the drive's group, signs out with the handed-over cookies and deletes the file"

# ------------------------------------------------------------------------------------------- the drive's own exit codes
declare -A drive_result=([exit:1]="1 red journeys=1" [exit:7]="1 red journeys=7" [exit:3]="3 skipped journeys=3")
for mode in exit:1 exit:7 exit:3; do
  read -r expected_status expected_result expected_code <<<"${drive_result[$mode]}"
  case_name="drive-${mode/:/-}"
  journeys_run "$case_name" "$mode"
  expect_result "$case_name" "$expected_status" "$expected_result"
  grep -q "$expected_code" "$output_file" || refuse "$case_name: the result line holds not $expected_code"
  if [ "$expected_result" = red ]; then
    grep -qE "^live:check: hopin red .*step=journeys\$" "$output_file" || refuse "$case_name: the result line names not the step journeys"
  else
    ! grep -q 'step=' "$output_file" || refuse "$case_name: a skipped result names a step"
  fi
  kept_secret "$case_name"
  left_clean "$case_name"
  stopped_before_deleting "$case_name"
  checkout_unchanged "$case_name"
  echo "the app's exit ${mode#exit:} is $expected_result, and the person is signed out and disabled with the file deleted"
done

# ---------------------------------------------------------------------------------------- the read-back of the session
journeys_run keeps-session exit:0 FAKE_LOGOUT_KEEPS_SESSION=true
[ "$status" = 1 ] || refuse "keeps-session: exit $status, not 1"
grep -qE '^live:check: hopin red .*step=sign-out$' "$output_file" || refuse "keeps-session: the result line names not the step sign-out"
grep -q "may remain: .*the person's hopin session" "$output_file" || refuse "keeps-session: the output names no hopin session"
grep -q 'account-after=204' "$output_file" || refuse "keeps-session: the account was not read back with the handed-over cookies"
kept_secret keeps-session
[ "$(<"$state/enabled")" = false ] && [ ! -s "$state/credentials" ] || refuse "keeps-session: the person is enabled or holds a credential"
! compgen -G "$runtime/live-check/[chs]*" >/dev/null || refuse "keeps-session: a file of the run remains"
echo "an app that keeps its session after the sign-out makes the run red, names the session and still disables the person"

journeys_run unreadable-jar exit:0 FAKE_JAR_GARBAGE=true
expect_result unreadable-jar 1 red
grep -qE '^live:check: hopin red .*step=storage-state$' "$output_file" || refuse "unreadable-jar: the result line names not the step storage-state"
no_event 'drive: started' || refuse "unreadable-jar: the drive ran"
kept_secret unreadable-jar
left_clean unreadable-jar
echo "a jar line the conversion cannot read is red before the drive, with no cookie in the output"

# ------------------------------------------------------------------------------------------- an app with a second host
# presentator's client redirects to a second host, whose session route is read back after Keycloak's back-channel ends it.
checked_app=presentator
second_label=presentator-talk
lobby_host="$(app_host presentator)"
talk_host="$(app_host "$second_label")"
talk_read_back="curl: second-host account keycloak=ended file=present"
both_read_backs="sign-out=200 account-after=401 $second_label-account-after=401"
cookies_of() { printf 'session,%s,/,-1,true,true,Lax theme,%s,/,4102444800,false,false,Lax' "$1" "$1"; }

journeys_run two-hosts exit:0
expect_result two-hosts 0 green
kept_secret two-hosts
left_clean two-hosts
checkout_unchanged two-hosts
[ "$(record_line origin)" = "https://$lobby_host" ] || refuse "two-hosts: the drive got origin '$(record_line origin)', not the lobby's"
[ "$(record_line cookies)" = "$(cookies_of "$lobby_host") $(cookies_of "$talk_host")" ] || refuse "two-hosts: the storage state holds '$(record_line cookies)'"
[ "$(record_line jar)" = "#HttpOnly_$lobby_host $lobby_host #HttpOnly_$talk_host $talk_host" ] || refuse "two-hosts: the jar holds '$(record_line jar)' during the drive"
[ "$(grep -c 'curl: sign-in form' "$state/log")" = 1 ] || refuse "two-hosts: the form was not posted exactly once"
grep -q "account=204 $second_label-start=303 $second_label-sso=302 $second_label-callback=303 $second_label-account=204 journeys=0 $both_read_backs" "$output_file" ||
  refuse "two-hosts: the result line holds not both hosts' codes"
in_order two-hosts 'drive: started' 'drive: stopped file=present' 'curl: logout' 'keycloak-logout' "$talk_read_back"
echo "two hosts: the drive gets the lobby's origin and one file of both hosts' cookies and no Keycloak cookie after one password post, and the talk session is read back after Keycloak's logout and before the file is deleted"

# red_at_second_host <case> <step> <environment assignment>...: red at that step before the drive, with everything cleaned up.
red_at_second_host() {
  local name="$1" step="$2"
  shift 2
  journeys_run "$name" exit:0 "$@"
  expect_result "$name" 1 red
  grep -qE "^live:check: presentator red .* step=$step\$" "$output_file" || refuse "$name: the result line names not the step $step"
  no_event 'drive: started' || refuse "$name: the drive ran"
  kept_secret "$name"
  left_clean "$name"
}
red_at_second_host talk-start-fails "$second_label-start" FAKE_SECOND_HOST=start-502
red_at_second_host talk-start-transport "$second_label-start" FAKE_SECOND_HOST=transport-fails
red_at_second_host talk-asks-for-a-form "$second_label-sso" FAKE_SECOND_HOST=login-page
[ "$(grep -c 'curl: sign-in form' "$state/log")" = 1 ] || refuse "talk-asks-for-a-form: a second form was posted"
red_at_second_host talk-foreign-callback "$second_label-sso" FAKE_SECOND_HOST=foreign-callback
red_at_second_host talk-refused-session "$second_label-account" FAKE_SECOND_HOST=refused-session
red_at_second_host talk-answers-200 "$second_label-account" FAKE_SECOND_HOST_CODE=200
red_at_second_host talk-answers-503 "$second_label-account" FAKE_SECOND_HOST_CODE=503
red_at_second_host lobby-form-refused sign-in-form FAKE_SIGNIN=refused
no_event 'second-host start' || refuse "lobby-form-refused: the second host was started"
red_at_second_host talk-unreadable-jar storage-state FAKE_JAR_GARBAGE=second-host
echo "a second host that fails to start, asks for a form, returns to another callback, refuses its session or answers another code is red at its own step before the drive, with no second form post and the person disabled; a refused first host never reaches it"

# talk_not_signed_out <case> <code> <environment assignment>: red at the talk read-back after the sign-out, naming the code.
talk_not_signed_out() {
  local name="$1" code="$2"
  journeys_run "$name" exit:0 "$3"
  [ "$status" = 1 ] || refuse "$name: exit $status, not 1"
  grep -qE "^live:check: presentator red .*$second_label-account-after=$code.* step=$second_label-sign-out\$" "$output_file" ||
    refuse "$name: the result line holds not the talk read-back and its step"
  grep -q "may remain: .*the person's $second_label session" "$output_file" || refuse "$name: the output names no talk session"
  kept_secret "$name"
  [ "$(<"$state/enabled")" = false ] && [ ! -s "$state/credentials" ] || refuse "$name: the person is enabled or holds a credential"
  ! compgen -G "$runtime/live-check/[chs]*" >/dev/null || refuse "$name: a file of the run remains"
}
talk_not_signed_out backchannel-fails 204 FAKE_BACKCHANNEL=fails
talk_not_signed_out talk-signed-out-answers-503 503 FAKE_SECOND_HOST_SIGNED_OUT=503
echo "a talk session left standing by the back-channel, or a talk session route answering 503 after the sign-out, is red with the read-back's code and step, names the talk session and still deletes the files and disables the person"

journeys_run lobby-keeps-session exit:0 FAKE_LOGOUT_KEEPS_SESSION=true
grep -qE "^live:check: presentator red .* step=sign-out\$" "$output_file" || refuse "lobby-keeps-session: the result line names not the step sign-out"
grep -q "$second_label-account-after=401" "$output_file" || refuse "lobby-keeps-session: the talk read-back did not run"
kept_secret lobby-keeps-session
echo "a lobby that keeps its session after the sign-out is red at sign-out, and the talk read-back still runs"

declare -A drive_ends=([exit:1]="1 red journeys=1" [exit:3]="3 skipped journeys=3" [signal:TERM:outer]="1 red")
for mode in exit:1 exit:3 signal:TERM:outer; do
  read -r expected_status expected_result _ <<<"${drive_ends[$mode]}"
  case_name="two-hosts-drive-${mode//:/-}"
  journeys_run "$case_name" "$mode"
  expect_result "$case_name" "$expected_status" "$expected_result"
  grep -q "$both_read_backs" "$output_file" || refuse "$case_name: a host was not read back"
  stopped_before_deleting "$case_name"
  kept_secret "$case_name"
  left_clean "$case_name"
done
[ "$(grep -c '^probe-run: term' "$state/log")" = 1 ] || refuse "two-hosts-drive-signal-TERM-outer: the gate did not get the signal once"
echo "the drive's exit 1, 3 and a TERM end with both hosts read back and the file deleted after them"

journeys_run two-hosts-killed signal:KILL:inner
expect_result two-hosts-killed 1 red
checked_app=skat
run_command two-hosts-killed
expect_result two-hosts-killed 0 green
grep -q "presentator-sign-out=200 presentator-account-after=401 presentator-$second_label-account-after=401" "$output_file" || refuse "two-hosts-killed: the heal did not read both hosts back"
kept_secret two-hosts-killed
left_clean two-hosts-killed
prepare_case two-hosts-killed-between jar-lobby:presentator
run_command two-hosts-killed-between
expect_result two-hosts-killed-between 0 green
grep -q "presentator-sign-out=200 presentator-account-after=401 presentator-$second_label-account-after=401" "$output_file" || refuse "two-hosts-killed-between: the heal did not read the talk host back"
left_clean two-hosts-killed-between
checked_app=presentator
journeys_run two-hosts-killed-rerun signal:KILL:inner
expect_result two-hosts-killed-rerun 1 red
run_command two-hosts-killed-rerun
expect_result two-hosts-killed-rerun 0 green
grep -q "presentator-presentator-talk-account-after=401" "$output_file" || refuse "two-hosts-killed-rerun: the heal did not prefix the talk read-back"
repeated_keys="$(sed -n 's/^live:check: presentator green (\(.*\))$/\1/p' "$output_file" | tr ' ' '\n' | sed 's/=.*//' | sort | uniq -d)"
[ -z "$repeated_keys" ] || refuse "two-hosts-killed-rerun: the result line holds $repeated_keys twice"
kept_secret two-hosts-killed-rerun
left_clean two-hosts-killed-rerun
echo "a run killed during the drive, or between the two sign-ins, is healed by the next run with both hosts read back, also when the next run is the app itself"
checked_app=hopin

# ---------------------------------------------------------------------------------------------------------- signals
for signal in HUP INT TERM; do
  case_name="signal-$signal"
  journeys_run "$case_name" "signal:$signal:outer"
  expect_result "$case_name" 1 red
  [ "$(grep -c '^probe-run: term' "$state/log")" = 1 ] || refuse "$case_name: the gate did not get the signal once"
  [ "$(grep -c '^live:check: hopin ' "$output_file")" = 1 ] && ! grep -q 'gate=' "$output_file" ||
    refuse "$case_name: not exactly the inner run's result line"
  grep -q 'drive: terminated' "$state/log" || refuse "$case_name: the drive did not end"
  kept_secret "$case_name"
  left_clean "$case_name"
  stopped_before_deleting "$case_name"
  checkout_unchanged "$case_name"
  echo "a $signal to the command is passed to the gate once, and the command returns after the inner run's result line, with the person disabled"
done

# After an INT to the group mise answers 130 whatever the command returns.
declare -A green_status=([HUP]=0 [INT]=130 [TERM]=0)
for signal in HUP INT TERM; do
  case_name="in-the-cleanup-$signal"
  prepare_journeys_case "$case_name" exit:0
  run_command "$case_name" FAKE_SIGNAL="$signal" FAKE_SIGNAL_AT=disable "${in_own_session[@]}"
  live_check_arguments=()
  [ -e "$state/signalled-disable" ] || refuse "$case_name: no signal at the disable: $(paste -sd'|' "$state/log")"
  expect_result "$case_name" "${green_status[$signal]}" green
  [ "$(grep -c '^live:check: hopin ' "$output_file")" = 1 ] || refuse "$case_name: a line beside the green one"
  left_clean "$case_name"
  kept_secret "$case_name"
done
echo "HUP, INT and TERM to the group at the cleanup's disable after a green journeys run leave the green line alone"

journeys_run killed-at-k signal:TERM:outer FAKE_GATE_K_PASSES=true
expect_result killed-at-k 1 red
[ "$(grep '^live:check: hopin ' "$output_file")" = 'live:check: hopin red (gate=143)' ] ||
  refuse "killed-at-k: the gate's red is not the one result line"
echo "a signalled run whose inner run is killed before its result line gets the gate's red alone"

journeys_run kill-inner signal:KILL:inner
expect_result kill-inner 1 red
{ last_line="$(grep '^live:check: hopin ' "$output_file" | tail -n 1)" &&
  grep -qE '^live:check: hopin red \(gate=137\)$' <<<"$last_line"; } || refuse "kill-inner: the last line is not the gate's red"
[ "$(<"$state/enabled")" = true ] && [ -e "$runtime/live-check/cookies-hopin" ] && [ -e "$runtime/live-check/storage-state-hopin.json" ] ||
  refuse "kill-inner: the killed run left no person, jar and file for the heal"
checked_app=skat
live_check_arguments=()
run_command kill-inner
expect_result kill-inner 0 green
grep -q "hopin-sign-out=200 hopin-account-after=401" "$output_file" || refuse "kill-inner: the heal did not read hopin's session back"
grep -q 'curl: logout read-only' "$state/log" || refuse "kill-inner: the heal rewrote the handed-over jar"
kept_secret kill-inner
left_clean kill-inner
checked_app=hopin
echo "a run killed untrapped leaves the person, the jar and the file, and the next run of another app signs the jar out and deletes the file"

prepare_journeys_case killed-leader signal:TERM:outer
: >"$state/leader-ignores-term"
run_command killed-leader
expect_result killed-leader 1 red
no_job_notice killed-leader
kept_secret killed-leader
left_clean killed-leader
live_check_arguments=()
echo "a drive that ignores TERM and is ended by the KILL leaves no job notice and no path in the command's output"

prepare_journeys_case killed-leader-unreadable signal:TERM:outer
: >"$state/leader-ignores-term"
run_command killed-leader-unreadable FAKE_FAIL=listing
expect_result killed-leader-unreadable 1 red
grep -q 'may remain: .*the processes of the journeys drive' "$output_file" || refuse "killed-leader-unreadable: the output names no process of the drive"
no_job_notice killed-leader-unreadable
kept_secret killed-leader-unreadable
[ "$(<"$state/enabled")" = false ] || refuse "killed-leader-unreadable: the person is enabled"
live_check_arguments=()
echo "a drive ended by the KILL whose processes cannot be listed leaves no job notice and no path in the command's output, so the run is red and names the processes as may remain, with the person disabled"

journeys_run self-killed-leader signal:KILL:self
expect_result self-killed-leader 1 red
grep -q 'journeys=137' "$output_file" || refuse "self-killed-leader: the output holds no journeys=137"
no_job_notice self-killed-leader
kept_secret self-killed-leader
left_clean self-killed-leader
echo "a drive that kills itself is red with journeys=137 and leaves no job notice and no path in the command's output"

# -------------------------------------------------------------------------------------- what an earlier run left behind
leave_handed_over_run hopin leftover-run
checked_app=skat
run_command leftover-run
expect_result leftover-run 0 green
grep -q "leftovers were cleaned up first" "$output_file" || refuse "leftover-run: the output says nothing of the heal"
in_order leftover-run 'curl: logout read-only' 'write enabled=false' 'brute-force-cleared'
kept_secret leftover-run
left_clean leftover-run
checked_app=hopin
echo "a storage state and a handed-over jar of an earlier run are deleted and signed out first"

leave_handed_over_run hopin leftover-keeps-session
run_command leftover-keeps-session FAKE_LOGOUT_KEEPS_SESSION=true
[ "$status" = 1 ] || refuse "leftover-keeps-session: exit $status, not 1"
grep -q "may remain: .*the person's hopin session" "$output_file" || refuse "leftover-keeps-session: the output names no hopin session"
! compgen -G "$runtime/live-check/[chs]*" >/dev/null || refuse "leftover-keeps-session: a file of the run remains"
echo "the heal's read-back of a handed-over jar names a session the app kept"

# ------------------------------------------------------------------------------------------- the gate's own statuses
for gate_status in 75 2 69 130; do
  case_name="gate-$gate_status"
  journeys_run "$case_name" exit:0 FAKE_GATE_STATUS="$gate_status"
  if [ "$gate_status" = 75 ]; then
    expect_result "$case_name" 3 skipped
    grep -q "^live:check: hopin skipped reason=load\$" "$output_file" || refuse "$case_name: the line is not skipped reason=load"
  else
    expect_result "$case_name" 1 red
    grep -q "^live:check: hopin red (gate=$gate_status)\$" "$output_file" || refuse "$case_name: the line is not red (gate=$gate_status)"
  fi
  [ "$(grep -vc '^probe-run: \|^mise: tasks' "$state/log")" = 0 ] || refuse "$case_name: a call past the gate: $(paste -sd'|' "$state/log")"
  [ ! -e "$runtime/live-check" ] || refuse "$case_name: the run made its lock directory"
done
echo "the gate's load timeout is skipped and its other failures red, each with no lock, no stack call and no write"

journeys_run gate-killed exit:0 FAKE_GATE_STATUS=KILL
expect_result gate-killed 1 red
grep -q "^live:check: hopin red (gate=137)\$" "$output_file" || refuse "gate-killed: the line is not red (gate=137)"
no_job_notice gate-killed
echo "a gate that is ended by the KILL is red with gate=137 and leaves no job notice in the command's output"

journeys_run gate-killed-after-term signal:TERM:outer FAKE_GATE_KILLED_AFTER_TERM=true
expect_result gate-killed-after-term 1 red
grep -q "^live:check: hopin red (gate=137)\$" "$output_file" || refuse "gate-killed-after-term: the line is not red (gate=137)"
no_job_notice gate-killed-after-term
kept_secret gate-killed-after-term
left_clean gate-killed-after-term
echo "a gate that gets the TERM once and then ends itself by the KILL is red with gate=137 and leaves no job notice in the command's output"

prepare_journeys_case lock-held exit:0 enabled
mkdir -m 700 "$runtime/live-check"
exec {lock_descriptor}>"$runtime/live-check/lock"
flock --nonblock "$lock_descriptor"
run_command lock-held
live_check_arguments=()
exec {lock_descriptor}>&-
expect_result lock-held 4 refused
! grep -q 'gate=' "$output_file" || refuse "lock-held: the gate added a line to the inner run's refusal"
no_event 'kubectl\|drive' || refuse "lock-held: the stack or the drive was called: $(paste -sd'|' "$state/log")"
[ "$(<"$state/enabled")" = true ] || refuse "lock-held: a person was written"
echo "a held lock gives the inner run's refused with exit 4 and nothing of the gate's"

journeys_run listing-unreadable exit:0 FAKE_FAIL=listing
expect_result listing-unreadable 1 red
grep -q 'may remain: .*the processes of the journeys drive' "$output_file" || refuse "listing-unreadable: the output names no process of the drive"
in_order listing-unreadable 'drive: started' 'drive: stopped'
kept_secret listing-unreadable
[ "$(<"$state/enabled")" = false ] || refuse "listing-unreadable: the person is enabled"
echo "a process listing that cannot be read leaves the drive's processes unproven gone, so the run is red and names them, with the person disabled"

prepare_journeys_case ignores-term exit:0
echo ignores-term >"$state/straggler-mode"
run_command ignores-term
expect_result ignores-term 0 green
grace_microseconds=$(($(<"$state/straggler-gone") - $(<"$state/straggler-term")))
[ "$grace_microseconds" -ge $((drive_stop_seconds * 1000000)) ] || refuse "ignores-term: the process ignoring TERM was given $grace_microseconds microseconds, not $drive_stop_seconds seconds"
[ "$grace_microseconds" -le $(((drive_stop_seconds + call_seconds) * 1000000)) ] || refuse "ignores-term: the process ignoring TERM was given $grace_microseconds microseconds, more than $drive_stop_seconds seconds and a listing"
no_event 'drive: stopped' || refuse "ignores-term: the process that ignores TERM was stopped by it"
kept_secret ignores-term
left_clean ignores-term
live_check_arguments=()
echo "a process of the drive that ignores TERM is killed after the stop's seconds and the run is green"

# ----------------------------------------------------------------------------------------------------- the checkout
# refused_checkout <case>: runs the journeys tier on the checkout set beforehand and expects the refusal.
refused_checkout() {
  local name="$1"
  prepare_checked_out_case "$name" exit:0
  run_command "$name"
  live_check_arguments=()
  expect_result "$name" 1 red
  grep -qE "^live:check: hopin red step=checkout\$" "$output_file" || refuse "$name: the result line names not the step checkout"
  [ "$(grep -vc '^mise: tasks' "$state/log")" = 0 ] || refuse "$name: a call past the refusal: $(paste -sd'|' "$state/log")"
  [ ! -e "$runtime/live-check" ] || refuse "$name: the run made its lock directory"
  checkout_unchanged "$name"
}
make_checkout foreign-repository overnightworks/skat
refused_checkout foreign-repository
echo "a checkout of another app's repository is refused with no write"
checkout="$work_directory/no-work-tree"
mkdir "$checkout"
refused_checkout no-work-tree
echo "a directory that is no git work tree is refused with no write"
make_checkout no-task overnightworks/hopin none
refused_checkout no-task
echo "a checkout whose mise lists no live:journeys is refused with no write"
make_checkout subdirectory overnightworks/hopin
mkdir "$checkout/sub"
cp "$checkout/mise.toml" "$checkout/sub/mise.toml"
checkout="$checkout/sub"
refused_checkout subdirectory
echo "a subdirectory of the app's work tree is refused with no write"

for origin_case in "origin-scp-form git@github.com:overnightworks/$checked_app.git" "origin-ssh-form ssh://git@github.com/overnightworks/$checked_app.git"; do
  checkout_origin="${origin_case#* }"
  journeys_run "${origin_case%% *}" exit:0
  expect_result "${origin_case%% *}" 0 green
done
unset checkout_origin
echo "an origin in the ssh forms of the app's repository is accepted"

for usage_case in "unknown-tier --tier weekly" "checkout-without-tier --checkout $work_directory" "tier-without-checkout --tier journeys"; do
  case_name="${usage_case%% *}"
  prepare_case "usage-$case_name"
  live_check_arguments=(${usage_case#* })
  run_command "usage-$case_name"
  live_check_arguments=()
  [ "$status" = 1 ] || refuse "usage-$case_name: exit $status, not 1"
  [ "$(sed -n 1p "$output_file")" = 'usage: mise run live:check <app> [--tier journeys --checkout <dir>]' ] || refuse "usage-$case_name: not the usage"
  ! grep -q '^live:check: ' "$output_file" || refuse "usage-$case_name: a result line"
  [ ! -s "$state/log" ] || refuse "usage-$case_name: the stack was called: $(paste -sd'|' "$state/log")"
done
echo "an unknown tier, a checkout without the journeys tier and the journeys tier without a checkout are the usage refusal"

prepare_case sign-in-tier
live_check_arguments=(--tier sign-in)
run_command sign-in-tier
live_check_arguments=()
expect_result sign-in-tier 0 green
no_event 'probe-run\|drive' || refuse "sign-in-tier: the gate or the drive was used: $(paste -sd'|' "$state/log")"
left_clean sign-in-tier
echo "the sign-in tier runs with no gate and no drive"

# The limit counts the calls of one cleanup. The longest is the sign-in tier's for an app with a back-channel logout and a
# second host, with its one credential; it starts after the request to the public back-channel route.
checked_app=presentator
prepare_case longest-cleanup
run_command longest-cleanup
expect_result longest-cleanup 0 green
left_clean longest-cleanup
calls_of_the_cleanup="$(sed '1,\|/auth/backchannel-logout$|d' "$state/calls" | wc -l)"
[ "$calls_of_the_cleanup" -eq "$cleanup_calls" ] ||
  refuse "longest-cleanup: the cleanup made $calls_of_the_cleanup calls, the limit counts $cleanup_calls"
echo "the longest cleanup makes as many calls as the limit counts"
