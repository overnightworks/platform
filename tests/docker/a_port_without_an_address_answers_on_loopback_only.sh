#!/usr/bin/env bash
# a_port_without_an_address_answers_on_loopback_only.sh [<interface> [<command prefix>...]]: a port that Docker publishes
# without an address answers on 127.0.0.1 and on no global address of the interface, by default the default route's, both
# on Docker's default network and on a network created now. The command prefix asks the interface's addresses from where
# it runs. A control port published on 0.0.0.0 and [::] must answer on each of them, so that a refusal means something
# and a port opened on purpose works. Needs PROBE_IMAGE; changes no setting and needs no sudo.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
image="${PROBE_IMAGE:?the image whose busybox httpd serves each port}"
interface="${1:-$(ip -4 route show default | awk 'NR == 1 { for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1) }')}"
[ $# -eq 0 ] || shift
prefix=("$@")
[ -n "$interface" ] || fail "no default route names an interface"

# global_addresses <-4|-6>: the interface's global addresses of the family.
global_addresses() { ip -o "$1" address show dev "$interface" scope global | awk '{ sub("/.*", "", $4); print $4 }'; }
mapfile -t ipv4_addresses < <(global_addresses -4)
mapfile -t ipv6_addresses < <(global_addresses -6)
[ "${#ipv4_addresses[@]}" -gt 0 ] || fail "$interface has no global IPv4 address"
[ "${#ipv6_addresses[@]}" -gt 0 ] || fail "$interface has no global IPv6 address"

# The name of the network and the start of each container's name.
name="published-port-$$"
ports=(default new control)

cleanup() {
  local status=$?
  docker rm --force "${ports[@]/#/$name-}" >/dev/null || status=1
  docker network rm --force "$name" >/dev/null || status=1
  exit "$status"
}
trap cleanup EXIT

# serve <port> <docker run option>...: a container whose httpd serves an empty directory on its port 8080.
serve() {
  local port="$1"
  shift
  docker run --detach --name "$name-$port" --read-only --user 65534 --cap-drop ALL --security-opt no-new-privileges \
    --tmpfs /empty "$@" "$image" httpd -f -p 8080 -h /empty >/dev/null
}
docker network create "$name" >/dev/null
serve default --publish 8080
serve new --network "$name" --publish 8080
serve control --publish 0.0.0.0::8080 --publish '[::]::8080'

# The PC's port of each publication; a port with no IPv6 publication is asked on its IPv4 one's number.
declare -A ipv4_port=() ipv6_port=()
for port in "${ports[@]}"; do
  mapfile -t publications < <(docker port "$name-$port" 8080/tcp)
  for publication in "${publications[@]}"; do
    if [[ $publication == \[* ]]; then ipv6_port[$port]=${publication##*:}; else ipv4_port[$port]=${publication##*:}; fi
  done
  [ -n "${ipv4_port[$port]:-}" ] || fail "the $port port is published on no IPv4 address"
  ipv6_port[$port]=${ipv6_port[$port]:-${ipv4_port[$port]}}
done

# An answer is an HTTP response: Docker's proxy accepts a connection before the server runs.
request=(curl --silent --noproxy '*' --output /dev/null --max-time 5)
for port in "${ports[@]}"; do
  until_true 30 "the $port port answers on 127.0.0.1" "${request[@]}" "http://127.0.0.1:${ipv4_port[$port]}/"
done

breaches=0
breach() {
  echo "::error::$1"
  breaches=$((breaches + 1))
}
for address in "${ipv4_addresses[@]}" "${ipv6_addresses[@]}"; do
  for port in "${ports[@]}"; do
    if [[ $address == *:* ]]; then url="http://[$address]:${ipv6_port[$port]}/"; else url="http://$address:${ipv4_port[$port]}/"; fi
    if "${prefix[@]}" "${request[@]}" "$url"; then
      [ "$port" = control ] || breach "a port published without an address on the $port network answered on $address"
    else
      [ "$port" != control ] || breach "the control, published on 0.0.0.0 and [::], did not answer on $address"
    fi
  done
done
[ "$breaches" -eq 0 ] || exit 1
echo "a port published without an address, on the default and on a new network, answers on 127.0.0.1 and on none of ${ipv4_addresses[*]} ${ipv6_addresses[*]} of $interface, where the control answers"
