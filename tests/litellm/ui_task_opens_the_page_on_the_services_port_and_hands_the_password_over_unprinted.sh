#!/usr/bin/env bash
# Spec: OPS-40, OPS-41, OPS-42.
# Drive `mise run litellm:ui` (scripts/litellm_ui.sh) against a fake kubectl, wl-copy and xdg-open, for what the cluster
# cannot arrange: the task forwards service/litellm to 127.0.0.1 at the Service's own port for at most one hour, opens /ui
# there and puts the Secret's ui_password on the clipboard, while the password reaches neither the output (tracing
# included) nor any argument and the master key is never read, and the clipboard is cleared when the run ends; a busy
# port, a LiteLLM without a Ready pod and a username or password that is empty or longer than one line are refused before
# any forward starts or anything reaches the clipboard.
# Usage: mise exec -- tests/litellm/ui_task_opens_the_page_on_the_services_port_and_hands_the_password_over_unprinted.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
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

# The fake cluster answers what the task reads and starts; every call's arguments are recorded.
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >>"$FAKE_WORK/kubectl-arguments"
case "$*" in
  *"get service litellm "*) printf '%s' "$FAKE_PORT" ;;
  *" wait pod "*) [ "$FAKE_READY" = yes ] ;;
  *"get secret litellm "*"ui_username"*) printf '%s' "$FAKE_USERNAME" | base64 --wrap=0 ;;
  *"get secret litellm "*"ui_password"*) printf '%s' "$FAKE_PASSWORD" | base64 --wrap=0 ;;
  *port-forward*)
    echo started >>"$FAKE_WORK/forwards"
    echo "Forwarding from 127.0.0.1:$FAKE_PORT -> 4000"
    exec "$FAKE_SLEEP" 3600 ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1 ;;
esac
FAKE
# timeout records its arguments and runs the real one, so that the limit of the forward is seen.
cat >"$fake_bin/timeout" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_WORK/timeout-arguments"
exec "$FAKE_TIMEOUT" "$@"
FAKE
cat >"$fake_bin/wl-copy" <<'FAKE'
#!/usr/bin/env bash
if [ "${1-}" = --clear ]; then : >"$FAKE_WORK/clipboard"; echo cleared >>"$FAKE_WORK/clipboard-clears"; else cat >"$FAKE_WORK/clipboard"; fi
FAKE
cat >"$fake_bin/xdg-open" <<'FAKE'
#!/usr/bin/env bash
echo "$1" >>"$FAKE_WORK/opened"
FAKE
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

# drive <name> <ready: yes|no> <username> <password> [<port>]: runs the task in $work_directory/<name> in the background,
# with tracing on, and sets directory and port; `finish` waits for it and sets status.
directory="" port="" task_pid=""
drive() {
  local name="$1"
  directory="$work_directory/$name"
  mkdir "$directory"
  port="${5-$(free_port)}"
  FAKE_WORK="$directory" FAKE_PORT="$port" FAKE_READY="$2" FAKE_USERNAME="$3" FAKE_PASSWORD="$4" FAKE_SLEEP="$real_sleep" \
    FAKE_TIMEOUT="$real_timeout" PATH="$fake_bin:$PATH" KUBECONFIG=/nonexistent MISE_DISABLE_TOOLS=kubectl \
    bash -x "$repository_root/scripts/litellm_ui.sh" >"$directory/output" 2>&1 &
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
  ! grep -rqF -- "$password" "$directory/output" "$directory/kubectl-arguments" "$directory/timeout-arguments" "$directory/opened" 2>/dev/null ||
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

# A run that signs in: the page opens at the Service's port, the clipboard holds the password, and a TERM ends the forward
# and clears the clipboard.
drive served yes "$username" "$password"
until [ -f "$directory/opened" ] || ! kill -0 "$task_pid" 2>/dev/null; do "$real_sleep" 0.1; done
[ -f "$directory/opened" ] || fail "served: the task ended before it opened the page: $(cat "$directory/output")"
[ "$(cat "$directory/opened")" = "http://127.0.0.1:$port/ui" ] || fail "served: the browser was sent to $(cat "$directory/opened")"
grep -q -- "port-forward service/litellm $port:$port --address 127.0.0.1\$" "$directory/kubectl-arguments" ||
  fail "served: the forward is no $port:$port on the Service at 127.0.0.1: $(cat "$directory/kubectl-arguments")"
grep -q -- "^1h kubectl .* port-forward service/litellm " "$directory/timeout-arguments" ||
  fail "served: the forward does not end after one hour: $(cat "$directory/timeout-arguments")"
[ "$(cat "$directory/clipboard")" = "$password" ] || fail "served: the clipboard does not hold the password"
grep -qF -- "$username" "$directory/output" || fail "served: the output does not name the username"
kill -TERM "$task_pid"
finish
[ "$status" = 143 ] || fail "served: a TERM ended the task with $status, not 143"
[ -s "$directory/clipboard-clears" ] && [ ! -s "$directory/clipboard" ] || fail "served: the clipboard was not cleared"
echo "served: /ui opens at 127.0.0.1:$port, the password is on the clipboard and leaves it when the task ends"
keeps_values_out served
echo "served: the password is in no traced output or argument, and the master key is never asked for"

# A busy port.
busy_port="$(free_port)"
listen_on "$busy_port" "$work_directory/busy-listening"
drive busy yes "$username" "$password" "$busy_port"
refused busy "is busy"

# No Ready pod.
drive not-ready no "$username" "$password"
refused not-ready "no pod of LiteLLM is Ready"

# A username or password that is empty or more than one line.
drive empty-password yes "$username" ""
refused empty-password "ui_password is not exactly one printable line"
drive two-line-password yes "$username" "$password"$'\n'"second"
refused two-line-password "ui_password is not exactly one printable line"
drive empty-username yes "" "$password"
refused empty-username "ui_username is not exactly one printable line"
