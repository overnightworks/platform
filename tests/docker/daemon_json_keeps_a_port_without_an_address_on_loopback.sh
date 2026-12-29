#!/usr/bin/env bash
# Proves that Docker with the daemon.json the bootstrap installs publishes a port that names no address on 127.0.0.1 only,
# and that it takes both of its keys: without `ip` the default network is open, without `default-network-opts` a new one.
# The judge asks from a network namespace on a veth pair, a second device. The cell replaces the machine's daemon.json
# and restarts Docker, so it runs only in CI, and puts the file it found back. Needs PROBE_IMAGE.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
require_ci
export PATH="$HOME/.local/bin:$PATH"
source_file=host/docker/daemon.json
declared_notifying_target_of "$source_file" mise.toml
target="$declared_target"
judge="$(dirname "${BASH_SOURCE[0]}")/a_port_without_an_address_answers_on_loopback_only.sh"
namespace=second-device
runner_end=second-device0
device_end=second-device1
runner_ipv4=192.0.2.1
runner_ipv6=fd00:192:0:2::1
scratch="$(mktemp -d)"
[ ! -e "$target" ] || cp "$target" "$scratch/found.json"

# Docker's unit allows 3 starts a minute, so each restart clears the count first.
restart_docker() {
  sudo systemctl reset-failed docker
  sudo systemctl restart docker
}

# use_daemon_json <file>: Docker runs with the file as its daemon.json.
use_daemon_json() {
  sudo install -D -m 0644 "$1" "$target"
  restart_docker
}

cleanup() {
  [ ! -e "/sys/class/net/$runner_end" ] || sudo ip link delete "$runner_end"
  [ ! -e "/run/netns/$namespace" ] || sudo ip netns delete "$namespace"
  if [ -e "$scratch/found.json" ]; then
    use_daemon_json "$scratch/found.json"
  else
    sudo rm -f "$target"
    restart_docker
  fi
  # The job's next restart of Docker meets an empty count.
  sudo systemctl reset-failed docker
  rm -rf "$scratch"
}
trap cleanup EXIT

sudo ip netns add "$namespace"
sudo ip link add "$runner_end" type veth peer name "$device_end" netns "$namespace"
# nodad: a fresh IPv6 address does not answer until its duplicate check ends.
sudo ip address add "$runner_ipv4/24" dev "$runner_end"
sudo ip address add "$runner_ipv6/64" dev "$runner_end" nodad
sudo ip link set "$runner_end" up
sudo ip -n "$namespace" address add 192.0.2.2/24 dev "$device_end"
sudo ip -n "$namespace" address add fd00:192:0:2::2/64 dev "$device_end" nodad
sudo ip -n "$namespace" link set "$device_end" up
sudo ip -n "$namespace" link set lo up
ask=("$judge" "$runner_end" sudo ip netns exec "$namespace")

# expect_open <change to daemon.json> <network>: the judge names the network on the runner's IPv4 and IPv6 address. Each
# family has its own expectation, so a judge that stops asking one of them is noticed.
expect_open() {
  local address
  for address in "$runner_ipv4" "$runner_ipv6"; do
    expect_breach "daemon.json without $1" "on the $2 network answered on $address" "${ask[@]}"
  done
}

use_daemon_json "$source_file"
"${ask[@]}"

jq 'del(.ip)' "$source_file" >"$scratch/without-ip.json"
use_daemon_json "$scratch/without-ip.json"
expect_open ip default

jq 'del(."default-network-opts")' "$source_file" >"$scratch/without-default-network-opts.json"
use_daemon_json "$scratch/without-default-network-opts.json"
expect_open default-network-opts new
