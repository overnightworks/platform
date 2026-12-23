#!/usr/bin/env bash
# Spec: OPS-40, OPS-41, OPS-42.
# Drive `mise run litellm:ui` (scripts/litellm_ui.sh) against a fake kubectl, wl-copy and xdg-open, for what the cluster
# cannot arrange: the task forwards service/litellm to 127.0.0.1 at the Service's own port for at most one hour, while
# the password reaches neither the output (tracing included) nor any argument and the master key is never read; a busy
# port, a LiteLLM whose Deployment is not Available (a Failed pod beside a Ready one does not refuse) and a username or
# password that is empty or longer than one line are refused before any forward starts or anything reaches the
# clipboard. However a run through `mise run` ends short of SIGKILL, by HUP, INT or TERM, during the copy, by a closed
# terminal or by the forward ending, the password leaves the clipboard and no forward or scratch directory stays, and a
# clear that fails is said. The page, the clipboard and the username are proven by the k3d cell
# tests/litellm/page_signs_in_through_a_port_forward_and_keeps_a_keys_fields.sh.
# Usage: mise exec -- tests/litellm/ui_task_forwards_the_services_port_on_the_loopback_keeps_the_password_unprinted_and_refuses_what_it_cannot_serve.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=desktop_stand_ins.sh
source "$repository_root/tests/litellm/desktop_stand_ins.sh"
# shellcheck source=own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
work_directory="$(mktemp -d)"
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
task_pid=""
# stop_all: ends the run a failed case leaves, with its session, and the listener, then the directory.
stop_all() {
  [ -z "$task_pid" ] || kill -KILL -- "-$task_pid" 2>/dev/null || true
  kill $(jobs -p) 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$work_directory"
}
trap stop_all EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

username=ui-fake-name
password=fake-ui-password-0123456789
real_sleep="$(command -v sleep)"
real_timeout="$(command -v timeout)"

# The fake cluster answers what the task reads and starts; every call's arguments are recorded. It holds a Failed pod
# beside the Ready one, so a wait on every pod never succeeds, and FAKE_READY says whether the Deployment is Available.
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >>"$FAKE_WORK/kubectl-arguments"
case "$*" in
  *"get service litellm "*) printf '%s' "$FAKE_PORT" ;;
  *" wait deployment/litellm "*"--for=condition=Available"*) [ "$FAKE_READY" = yes ] ;;
  *" wait pod "*) exit 1 ;;
  *"get secret litellm "*"ui_username"*) printf '%s' "$FAKE_USERNAME" | base64 --wrap=0 ;;
  *"get secret litellm "*"ui_password"*) printf '%s' "$FAKE_PASSWORD" | base64 --wrap=0 ;;
  *port-forward*)
    echo "$$" >>"$FAKE_WORK/forwards"
    echo "Forwarding from 127.0.0.1:$FAKE_PORT -> 4000"
    [ -z "${FAKE_FORWARD_ENDS-}" ] || {
      until [ -s "$FAKE_WORK/address" ]; do "$FAKE_SLEEP" 0.01; done
      exit 1
    }
    exec "$FAKE_SLEEP" 3600 ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1 ;;
esac
FAKE
# timeout records its arguments and runs the real one, so that the limit of the forward is seen. With
# STAND_IN_CLEAR_HANGS or STAND_IN_COPY_HANGS it cuts the limit of the clipboard's clear or copy short and keeps its -k,
# and what stands before it, so the case does not wait it out.
cat >"$fake_bin/timeout" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_WORK/timeout-arguments"
if [ "${*: -2}" = "wl-copy --clear" ]; then
  # The forwards that still run when the clipboard is cleared.
  while read -r forward; do
    ! kill -0 "$forward" 2>/dev/null || echo "$forward" >>"$FAKE_WORK/forwards-at-clear"
  done <"$FAKE_WORK/forwards"
  [ -z "${STAND_IN_CLEAR_HANGS-}" ] || [ "$1" != -k ] || set -- -k 0.5 0.5 wl-copy --clear
fi
if [ "${*: -1}" = wl-copy ] && [ -n "${STAND_IN_COPY_HANGS-}" ] && [ "${*: -4:1}" = -k ]; then
  set -- "${@:1:$#-4}" -k 2 2 wl-copy
fi
exec "$FAKE_TIMEOUT" "$@"
FAKE
write_desktop_stand_ins "$fake_bin"
chmod +x "$fake_bin"/*

# listen_on <port> <ready file>: holds the port on 127.0.0.1 until this cell ends, and creates the file once it listens.
listen_on() {
  python3 -I -c 'import pathlib, socket, sys, time
server = socket.socket()
server.bind(("127.0.0.1", int(sys.argv[1])))
server.listen()
pathlib.Path(sys.argv[2]).touch()
time.sleep(600)' "$1" "$2" &
  until [ -f "$2" ]; do "$real_sleep" 0.1; done
}
# free_port: a port nothing listens on, which the kernel hands out and no other run of this cell takes.
free_port() {
  python3 -I -c 'import socket
server = socket.socket()
server.bind(("127.0.0.1", 0))
print(server.getsockname()[1])'
}

# prepare <name> <ready: yes|no> <username> <password> [<port>]: a fresh directory $work_directory/<name>; sets
# directory, port and environment, the command a run of the task starts under.
directory="" port="" environment=()
prepare() {
  directory="$work_directory/$1"
  mkdir -p "$directory/tmp"
  port="${5-$(free_port)}"
  environment=(env FAKE_WORK="$directory" STAND_INS="$directory" FAKE_PORT="$port" FAKE_READY="$2" FAKE_USERNAME="$3"
    FAKE_PASSWORD="$4" FAKE_SLEEP="$real_sleep" FAKE_TIMEOUT="$real_timeout" PATH="$fake_bin:$PATH" TMPDIR="$directory/tmp"
    KUBECONFIG=/nonexistent MISE_DISABLE_TOOLS=kubectl,gh)
}
# drive <prepare argument>...: runs `runner`, by default the task's script with tracing on, in the background; `finish`
# waits for it, and for every process of its session when it leads one, and sets status.
runner=(bash -x "$repository_root/scripts/litellm_ui.sh")
drive() {
  prepare "$@"
  "${environment[@]}" "${runner[@]}" >"$directory/output" 2>&1 &
  task_pid=$!
}
status=0
finish() {
  [ "${runner[0]}" != "${in_own_session[0]}" ] || wait_for_session "$task_pid" ||
    fail "a process of the task outlived its end: $(cat "$directory/output")"
  status=0
  wait "$task_pid" || status=$?
  task_pid=""
}
# keeps_values_out <name>: the password is in no traced output, argument of a call or browser address, and no call asks
# for the master key.
keeps_values_out() {
  ! grep -rqF -- "$password" "$directory/output" "$directory/kubectl-arguments" "$directory/timeout-arguments" \
    "$directory/wl-copy-arguments" "$directory/address" 2>/dev/null ||
    fail "$1: the password reached the output or an argument"
  ! grep -q -- master_key "$directory/kubectl-arguments" 2>/dev/null || fail "$1: the task asked for the master key"
}
# refused <name> <text of the refusal>: the run ended 1 naming the refusal, started no forward and put nothing on the
# clipboard, keeping the values out.
refused() {
  finish
  [ "$status" = 1 ] || fail "$1: the task ended $status, not 1: $(cat "$directory/output")"
  grep -qF -- "$2" "$directory/output" || fail "$1: the output lacks '$2': $(cat "$directory/output")"
  [ ! -e "$directory/forwards" ] && [ ! -s "$directory/clipboard" ] || fail "$1: a forward started or the clipboard was filled"
  keeps_values_out "$1"
  echo "$1: refused naming '$2', with no forward and nothing on the clipboard"
}

# A run that signs in, which the k3d cell drives for the page, the clipboard and the username: what only this cell sees is
# the forward's arguments, its limit and the values kept out of every trace and argument, up to the TERM that ends it.
drive served yes "$username" "$password"
until [ -f "$directory/address" ] || ! kill -0 "$task_pid" 2>/dev/null; do "$real_sleep" 0.1; done
[ -f "$directory/address" ] || fail "served: the task ended before it opened the page: $(cat "$directory/output")"
grep -q -- "port-forward service/litellm $port:$port --address 127.0.0.1\$" "$directory/kubectl-arguments" ||
  fail "served: the forward is no $port:$port on the Service at 127.0.0.1: $(cat "$directory/kubectl-arguments")"
grep -q -- "^1h kubectl .* port-forward service/litellm " "$directory/timeout-arguments" ||
  fail "served: the forward does not end after one hour: $(cat "$directory/timeout-arguments")"
kill -TERM "$task_pid"
finish
[ "$status" = 143 ] || fail "served: a TERM ended the task with $status, not 143"
keeps_values_out served
echo "served: the forward is $port:$port at 127.0.0.1 for one hour, the password is in no traced output or argument, and the master key is never asked for"

# A busy port.
busy_port="$(free_port)"
listen_on "$busy_port" "$work_directory/busy-listening"
drive busy yes "$username" "$password" "$busy_port"
refused busy "is busy"

# A Deployment that is not Available.
drive not-ready no "$username" "$password"
refused not-ready "LiteLLM is not ready"

# A username or password that is empty or more than one line.
drive empty-password yes "$username" ""
refused empty-password "ui_password is not exactly one printable line"
drive two-line-password yes "$username" "$password"$'\n'"second"
refused two-line-password "ui_password is not exactly one printable line"
drive empty-username yes "" "$password"
refused empty-username "ui_username is not exactly one printable line"

# cleared <name>: the password reached the clipboard and is off it, no forward runs, the scratch directory is gone and
# the password is in no output or argument.
cleared() {
  [ -s "$directory/copies" ] || fail "$1: the password never reached the clipboard: $(cat "$directory/output")"
  [ ! -s "$directory/clipboard" ] || fail "$1: the password is still on the clipboard: $(cat "$directory/output")"
  ended_without_a_trace "$1"
}
# ended_without_a_trace <name>: no forward runs, the scratch directory is gone and the password is in no output or
# argument.
ended_without_a_trace() {
  local forward
  while read -r forward; do
    ! kill -0 "$forward" 2>/dev/null || fail "$1: the forward $forward still runs"
  done <"$directory/forwards"
  [ -z "$(ls -A "$directory/tmp")" ] || fail "$1: the scratch directory stays: $(ls "$directory/tmp")"
  keeps_values_out "$1"
}
# signed_in <name>: waits until the task opened the page, with the password on the clipboard.
signed_in() {
  wait_for_file "$directory/address" "$task_pid" && [ -s "$directory/clipboard" ] ||
    fail "$1: the task never signed in: $(cat "$directory/output")"
}

runner=("${in_own_session[@]}" mise --cd "$repository_root" run litellm:ui)
for signal_end in "${signal_ends[@]}"; do
  IFS=: read -r _ signal_name _ <<<"$signal_end"
  drive "$signal_end" yes "$username" "$password"
  signed_in "$signal_end"
  end_by_signal "$signal_end" "$task_pid"
  finish
  [ "$status" = "${signal_status[$signal_name]}" ] ||
    fail "$signal_end: mise run ended $status, not ${signal_status[$signal_name]}: $(cat "$directory/output")"
  cleared "$signal_end"
done
echo "HUP, INT and TERM to the group twice and HUP and TERM to mise run alone clear the clipboard, end the forward and remove the scratch directory"

for signal_name in HUP INT TERM; do
  STAND_IN_SIGNAL_AT_COPY="$signal_name" drive "during-copy-$signal_name" yes "$username" "$password"
  finish
  [ "$status" = "${signal_status[$signal_name]}" ] ||
    fail "during-copy-$signal_name: mise run ended $status, not ${signal_status[$signal_name]}: $(cat "$directory/output")"
  cleared "during-copy-$signal_name"
done
echo "a HUP, INT or TERM while wl-copy takes the password clears the clipboard"

STAND_IN_COPY_HANGS=yes drive copy-hangs yes "$username" "$password"
wait_for_file "$directory/copies" "$task_pid" || fail "copy-hangs: wl-copy never took the password: $(cat "$directory/output")"
kill -TERM "$task_pid"
finish
[ "$status" = 143 ] || fail "copy-hangs: mise run ended $status, not 143: $(cat "$directory/output")"
cleared copy-hangs
echo "a TERM to mise run alone while the copy does not end ends the task, which clears the clipboard"

STAND_IN_COPY_HANGS=yes drive copy-times-out yes "$username" "$password"
finish
[ "$status" = 1 ] && grep -q "wl-copy failed or did not finish copying the password" "$directory/output" ||
  fail "copy-times-out: the task ended $status without naming the copy: $(cat "$directory/output")"
cleared copy-times-out
echo "a copy that runs into its limit fails the task, which clears the clipboard"

prepare closed-terminal yes "$username" "$password"
status=0
in_terminal close "$directory/address" "$directory/output" "${environment[@]}" mise --cd "$repository_root" run litellm:ui ||
  status=$?
[ "$status" = 129 ] || fail "closed-terminal: mise run ended $status, not 129: $(cat "$directory/output")"
cleared closed-terminal
echo "a closed terminal clears the clipboard"

# A signal between the fork of the forward and the record of its pid: a DEBUG trap, which BASH_ENV puts into the task's
# shell, sends a TERM before the first command after the task's first background job.
cat >"$work_directory/signal-at-fork" <<'FAKE'
set -T
trap 'if [ "$BASHPID" = "$$" ] && [ -n "${!-}" ] && [ ! -e "$FAKE_WORK/signalled-at-fork" ]; then : >"$FAKE_WORK/signalled-at-fork"; kill -TERM "$$"; fi' DEBUG
FAKE
BASH_ENV="$work_directory/signal-at-fork" drive at-fork yes "$username" "$password"
finish
[ -e "$directory/signalled-at-fork" ] && [ "$status" = 143 ] ||
  fail "at-fork: the task ended $status, not 143 from the TERM at the fork: $(cat "$directory/output")"
[ -z "$(ls -A "$directory/tmp")" ] || fail "at-fork: the scratch directory stays: $(ls "$directory/tmp")"
keeps_values_out at-fork
echo "a TERM at the fork of the forward, before its pid is recorded, leaves no forward"

FAKE_FORWARD_ENDS=yes drive forward-ended yes "$username" "$password"
finish
[ "$status" = 1 ] && grep -q "the forward ended with status 1" "$directory/output" ||
  fail "forward-ended: the task ended $status without naming the forward: $(cat "$directory/output")"
cleared forward-ended
echo "a forward that ends by itself ends the task, which clears the clipboard"

for clear_failure in clear-fails:STAND_IN_CLEAR_FAILS clear-hangs:STAND_IN_CLEAR_HANGS; do
  IFS=: read -r case_name stand_in <<<"$clear_failure"
  export "$stand_in=yes"
  drive "$case_name" yes "$username" "$password"
  unset "$stand_in"
  signed_in "$case_name"
  kill -TERM -- "-$task_pid"
  finish
  [ "$status" = 143 ] || fail "$case_name: mise run ended $status, not 143: $(cat "$directory/output")"
  grep -q "the clipboard may still hold the password" "$directory/output" ||
    fail "$case_name: the task does not say that the clipboard may still hold the password: $(cat "$directory/output")"
  [ -s "$directory/forwards-at-clear" ] || fail "$case_name: the forward was ended before the clipboard was cleared"
  ended_without_a_trace "$case_name"
done
echo "a clear that fails or is cut because it does not end is said, and the forward and the scratch directory still go"
