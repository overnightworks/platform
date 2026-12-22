#!/usr/bin/env bash
# Spec: OPS-40, OPS-41, OPS-42.
# Drive `mise run litellm:ui` (scripts/litellm_ui.sh) against a fake kubectl, wl-copy and xdg-open, for what the cluster
# cannot arrange: the task forwards service/litellm to 127.0.0.1 at the Service's own port for at most one hour, while
# the password reaches neither the output (tracing included) nor any argument and the master key is never read; a busy
# port, a LiteLLM whose Deployment is not Available (a Failed pod beside a Ready one does not refuse) and a username or
# password that is empty or longer than one line are refused before any forward starts or anything reaches the
# clipboard. The page, the clipboard and the username are proven by the k3d cell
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
trap 'kill $(jobs -p) 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$work_directory"' EXIT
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
    echo started >>"$FAKE_WORK/forwards"
    echo "Forwarding from 127.0.0.1:$FAKE_PORT -> 4000"
    [ -n "${FAKE_SIGNAL_AGAIN-}" ] || exec "$FAKE_SLEEP" 3600
    # When the task ends the forward, a second signal reaches it, as mise forwards one the process group already got.
    script="$(ps -o ppid= -p "$PPID" | tr -d ' ')"
    "$FAKE_SLEEP" 3600 &
    trap 'kill "-$FAKE_SIGNAL_AGAIN" "$script"; kill $!; exit 0' TERM
    wait ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1 ;;
esac
FAKE
# timeout records its arguments and runs the real one, so that the limit of the forward is seen.
cat >"$fake_bin/timeout" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_WORK/timeout-arguments"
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

# drive <name> <ready: yes|no> <username> <password> [<port>]: runs `runner`, by default the task's script with tracing
# on, in $work_directory/<name> in the background, and sets directory and port; `finish` waits for it and sets status.
directory="" port="" task_pid=""
runner=(bash -x "$repository_root/scripts/litellm_ui.sh")
drive() {
  local name="$1"
  directory="$work_directory/$name"
  mkdir "$directory"
  port="${5-$(free_port)}"
  FAKE_WORK="$directory" STAND_INS="$directory" FAKE_PORT="$port" FAKE_READY="$2" FAKE_USERNAME="$3" FAKE_PASSWORD="$4" FAKE_SLEEP="$real_sleep" \
    FAKE_TIMEOUT="$real_timeout" PATH="$fake_bin:$PATH" KUBECONFIG=/nonexistent MISE_DISABLE_TOOLS=kubectl \
    "${runner[@]}" >"$directory/output" 2>&1 &
  task_pid=$!
}
status=0
finish() {
  status=0
  wait "$task_pid" || status=$?
}
# keeps_values_out <name>: the password is in no traced output, argument of a call or browser address, and no call asks
# for the master key.
keeps_values_out() {
  ! grep -rqF -- "$password" "$directory/output" "$directory/kubectl-arguments" "$directory/timeout-arguments" "$directory/address" 2>/dev/null ||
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

# A signal ends the forward and clears the clipboard: one to the `mise run` process alone with a second one while the
# task ends, one repeated to the task's script until it is gone, and one that comes while wl-copy takes the password.
runner=("${in_own_session[@]}" mise --cd "$repository_root" run litellm:ui)
for signalled in INT:130 TERM:143 HUP:129; do
  signal_name="${signalled%:*}"
  for arrival in to-mise-run repeated during-copy; do
    name="$arrival-$signal_name" again="" at_copy=""
    case "$arrival" in
      to-mise-run) again="$signal_name" ;;
      during-copy) at_copy="$signal_name" ;;
    esac
    FAKE_SIGNAL_AGAIN="$again" STAND_IN_SIGNAL_AT_COPY="$at_copy" drive "$name" yes "$username" "$password"
    if [ "$arrival" != during-copy ]; then
      until [ -f "$directory/address" ] || ! kill -0 "$task_pid" 2>/dev/null; do "$real_sleep" 0.1; done
      [ -s "$directory/clipboard" ] || fail "$name: the task never signed in: $(cat "$directory/output")"
    fi
    case "$arrival" in
      to-mise-run) kill "-$signal_name" "$task_pid" ;;
      repeated) repeat_signal "$signal_name" "$(pgrep -P "$task_pid")" || fail "$name: the task's script did not end" ;;
    esac
    wait_for_session "$task_pid" || fail "$name: a process of the task outlived the signal"
    finish
    [ "$status" = "${signalled#*:}" ] || fail "$name: mise run ended $status, not ${signalled#*:}: $(cat "$directory/output")"
    [ -f "$directory/clipboard" ] && [ ! -s "$directory/clipboard" ] ||
      fail "$name: the password is still on the clipboard, or never reached it"
    keeps_values_out "$name"
    echo "$name: the signal ends the forward and clears the clipboard"
  done
done
runner=(bash -x "$repository_root/scripts/litellm_ui.sh")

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
