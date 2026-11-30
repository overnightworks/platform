#!/usr/bin/env bash
# Case 1 of the fresh-machine run: the guest named by FRESH_MACHINE_NAME runs the Ubuntu release that ci.yml's bootstrap
# container names, and nothing the bootstrap installs is there yet.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
: "${FRESH_MACHINE_NAME:?the lxc name of the guest}"

expected_release="$(sed -n 's/^ *container: ubuntu:\([0-9][0-9.]*\)$/\1/p' .github/workflows/ci.yml)"
[[ $expected_release =~ ^[0-9]+\.[0-9]+$ ]] || fail "ci.yml names no single Ubuntu release for the bootstrap container: '$expected_release'"

in_guest() { lxc exec "$FRESH_MACHINE_NAME" -- "$@"; }

guest_release="$(in_guest sh -c '. /etc/os-release && echo "$VERSION_ID"')"
[ "$guest_release" = "$expected_release" ] || fail "the guest runs Ubuntu $guest_release, the bootstrap container $expected_release"

for program in mise docker k3s; do
  if in_guest sh -c 'command -v "$1"' _ "$program" >/dev/null; then
    fail "the guest holds $program before the first bootstrap run"
  fi
done
in_guest test ! -e /usr/local/bin/k3s || fail "the guest holds /usr/local/bin/k3s before the first bootstrap run"
echo "the guest runs Ubuntu $guest_release and holds no mise, no docker and no k3s"
