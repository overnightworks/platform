#!/usr/bin/env bash
# A script that sources scripts/loopback_forward.sh again while its forward runs, as one that sources admin_api.sh and then
# scripts/keycloak_kcadm.sh does, still ends that forward with stop_forward. Against a fake kubectl.
# Usage: mise exec -- tests/keycloak/a_second_source_of_the_forward_starter_keeps_the_running_forward.sh
set -euo pipefail
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
work_directory="$(mktemp -d)"
forward=""
finish() {
  [ -z "$forward" ] || kill "$forward" 2>/dev/null || true
  rm -rf "$work_directory"
}
trap finish EXIT
cat >"$work_directory/kubectl" <<'FAKE'
#!/usr/bin/env bash
echo "Forwarding from 127.0.0.1:8080 -> 8080"
exec sleep 600
FAKE
chmod +x "$work_directory/kubectl"
# mise puts its own kubectl before PATH, so the real one and the PC's kubeconfig may not be reachable.
export PATH="$work_directory:$PATH" KUBECONFIG=/nonexistent
[ "$(command -v kubectl)" = "$work_directory/kubectl" ] || fail "kubectl on PATH is not the fake"

# shellcheck source=../../scripts/loopback_forward.sh
source "$repository_root/scripts/loopback_forward.sh"
start_forward keycloak keycloak 8080 "$work_directory/forward.log" || fail "the forward did not start"
forward="$forward_pid"
# shellcheck source=../../scripts/keycloak_kcadm.sh
source "$repository_root/scripts/keycloak_kcadm.sh"
stop_forward
! kill -0 "$forward" 2>/dev/null || fail "the forward still runs after stop_forward"
echo "the second source kept the forward, and stop_forward ended it"
