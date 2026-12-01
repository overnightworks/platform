#!/usr/bin/env bash
# Writes what a fresh-machine run knows about its machine to the step summary and to the job log, since no API returns
# a step summary: KVM, lxc exec, the guest's memory and disk, the runner's disk, the guest image, ssh to github.com from
# the guest, and whether a TCP tunnel over lxc exec reaches a port on the guest's loopback. The tunnel trial records its
# result and never fails the run: it decides whether the cluster steps run through a tunnel or inside the guest.
set -eo pipefail
: "${FRESH_MACHINE_NAME:?the lxc name of the guest}"
: "${GITHUB_STEP_SUMMARY:?the step summary file}"
tunnel_port=18080
guest_port=8080

in_guest() { lxc exec "$FRESH_MACHINE_NAME" -- "$@"; }

record() {
  local title="$1" reading
  shift
  reading="$(mktemp)"
  { printf '\n### %s\n\n```\n' "$title"; "$@" 2>&1 || echo "exit status $?"; printf '```\n'; } >"$reading"
  tee -a "$GITHUB_STEP_SUMMARY" <"$reading"
  rm -f "$reading"
}

# A missing guest leaves the fingerprint empty; each reading below records its own failure and the next one still runs.
image_fingerprint="$(lxc config get "$FRESH_MACHINE_NAME" volatile.base_image 2>/dev/null || true)"
tunnel_trial() {
  local forwarder_command
  if in_guest sh -c 'command -v socat' >/dev/null; then
    forwarder_command="socat - TCP:127.0.0.1:$guest_port"
  elif in_guest sh -c 'command -v nc' >/dev/null; then
    forwarder_command="nc 127.0.0.1 $guest_port"
  elif in_guest sh -c 'command -v python3' >/dev/null; then
    in_guest sh -c 'cat > /tmp/forward.py' <<'EOF_FORWARDER'
import os, socket, sys, threading
connection = socket.create_connection(("127.0.0.1", int(sys.argv[1])))
def to_server():
    while data := os.read(0, 65536):
        connection.sendall(data)
    connection.shutdown(socket.SHUT_WR)
threading.Thread(target=to_server, daemon=True).start()
while data := connection.recv(65536):
    os.write(1, data)
EOF_FORWARDER
    forwarder_command="python3 /tmp/forward.py $guest_port"
  else
    echo "the guest has none of socat, nc and python3"
    return 1
  fi
  in_guest sh -c "mkdir -p /tmp/tunnel-trial && echo reached > /tmp/tunnel-trial/answer && cd /tmp/tunnel-trial && exec python3 -m http.server $guest_port --bind 127.0.0.1" >/dev/null 2>&1 &
  local server_pid=$!
  trap 'kill "$server_pid" 2>/dev/null || true' RETURN
  sudo apt-get install --yes --no-install-recommends socat >/dev/null
  socat "TCP-LISTEN:$tunnel_port,bind=127.0.0.1,fork,reuseaddr" "EXEC:lxc exec $FRESH_MACHINE_NAME --force-noninteractive -- $forwarder_command" &
  local tunnel_pid=$!
  trap 'kill "$server_pid" "$tunnel_pid" 2>/dev/null || true' RETURN
  local attempt
  for attempt in 1 2 3 4 5 6; do
    sleep 5
    if curl --silent --show-error --max-time 10 "http://127.0.0.1:$tunnel_port/answer"; then
      echo "the tunnel works through the guest's $forwarder_command"
      return 0
    fi
  done
  echo "no answer through the tunnel after $attempt tries"
  return 1
}

record "KVM on the runner" ls -l /dev/kvm
record "lxc exec reaches the guest" in_guest uname -srm
record "The guest's memory" in_guest free --mebi
record "The guest's disk" in_guest df --human-readable
record "The runner's disk" df --human-readable
record "The guest image (fingerprint ${image_fingerprint:-unread})" lxc image info "$image_fingerprint"
record "ssh-keyscan github.com from the guest" in_guest ssh-keyscan -T 10 github.com
record "TCP tunnel over lxc exec to the guest's loopback" tunnel_trial
