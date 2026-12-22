#!/usr/bin/env bash
# The command behind `mise run litellm:ui`: opens LiteLLM's own admin page on this PC. It forwards service/litellm to
# 127.0.0.1 at the Service's own port, so the page keeps one address, refuses a port that is busy and a LiteLLM whose
# Deployment is not Available, opens /ui in the browser and puts the page's password (key ui_password of the Secret
# litellm) on the clipboard, where it stays until the forward ends. The forward is the only way to the page, which no
# route of the front, tunnel or NetworkPolicy passes, and the master key never enters a browser. The username is
# printed; the password is never printed, put in an argument or a child's environment, and reaches no file but wl-copy's
# own 0600 temporary file, which wl-copy unlinks once opened and whose contents end with the clear at the end: it goes
# from kubectl's stdout through a shell variable to wl-copy's stdin.
# Tracing would print every decoded value, so it ends before any is read, without a line of its own.
{ set +x; } 2>/dev/null
set -euo pipefail
# [!-~] must mean printable ASCII.
export LC_ALL=C
# shellcheck source=loopback_forward.sh
source "$(dirname "${BASH_SOURCE[0]}")/loopback_forward.sh"

namespace=litellm
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
# A sitting at the page ends with the forward, which ends here at the latest.
forward_limit=1h
scratch="$(mktemp -d)"
clipboard_holds_password=false

fail() {
  echo "litellm:ui: $1" >&2
  exit 1
}
# on_exit: ends the forward and takes the password off the clipboard. mise forwards a signal the process group already
# got, so further signals are ignored and it runs to its end: by the signal's trap before its exit, as a second exit
# during on_exit would cut it short, and by on_exit for an end no signal started.
on_exit() {
  trap "" HUP INT TERM
  stop_forward
  if [ "$clipboard_holds_password" = true ]; then
    wl-copy --clear || echo "litellm:ui: the clipboard may still hold the password; copy something else over it" >&2
  fi
  rm -rf "$scratch"
}
trap on_exit EXIT
trap 'trap "" HUP INT TERM; exit 129' HUP
trap 'trap "" HUP INT TERM; exit 130' INT
trap 'trap "" HUP INT TERM; exit 143' TERM

# read_key <key>: sets value to the key of the Secret litellm, which must be one printable line.
value=""
read_key() {
  local data
  data="$(timeout --foreground "$read_timeout_seconds" kubectl --namespace "$namespace" get secret litellm \
    -o "jsonpath={.data.$1}")" || fail "reading the Secret litellm failed"
  decode "$data" || fail "the Secret litellm's $1 is no base64"
  value="$decoded"
  decoded=""
  [[ $value =~ ^[!-~]+$ ]] || fail "the Secret litellm's $1 is not exactly one printable line"
}

command -v wl-copy >/dev/null || fail "wl-copy is missing; the password goes to the clipboard and never to the terminal"
port="$(service_port "$namespace")" || fail "reading the Service litellm failed"
[[ $port =~ ^[0-9]+$ ]] || fail "the Service litellm names no port"
if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
  fail "port $port on 127.0.0.1 is busy; end what listens there and run the task again"
fi
# The Deployment decides whether LiteLLM serves; a Failed pod of an old ReplicaSet does not.
kubectl --namespace "$namespace" wait deployment/litellm --for=condition=Available \
  --timeout="${read_timeout_seconds}s" >/dev/null 2>&1 || fail "LiteLLM is not ready: its Deployment is not Available"
read_key ui_username
username="$value"
read_key ui_password
password="$value"
value=""

start_forward "$namespace" litellm "$port" "$scratch/forward.log" "$port" ||
  fail "kubectl port-forward to the Service litellm did not start on 127.0.0.1:$port: $(tail -n 1 "$scratch/forward.log")"
# Set before the copy, so that a signal during it still clears the clipboard.
clipboard_holds_password=true
printf '%s' "$password" | wl-copy || fail "wl-copy did not take the password"
password=""

page="http://127.0.0.1:$port/ui"
echo "litellm:ui: sign in at $page as $username with the password on the clipboard; Ctrl-C ends the forward and clears it, and so does $forward_limit"
xdg-open "$page" >/dev/null 2>&1 || echo "litellm:ui: no browser opened; open $page yourself"

forward_status=0
wait "$forward_pid" || forward_status=$?
forward_pid=""
if [ "$forward_status" = 124 ]; then
  echo "litellm:ui: the forward ended after $forward_limit"
else
  fail "the forward ended with status $forward_status"
fi
