# shellcheck shell=bash
# Sourced by the cells that call LiteLLM's admin routes through `kubectl port-forward`: the caller sets namespace and
# RUNNER_TEMP, sources tests/failure.sh and keeps forward, local_port and master_key as its variables. It defines the
# calls with a bearer, the cleanup step that is counted, the table's ConfigMap patch and the port-forward's start.
# api <bearer> <path> [<JSON body>]: a call to LiteLLM through the port-forward, which prints the reply; the bearer goes
# through curl's stdin.
api() {
  local body=()
  [ -z "${3-}" ] || body=(--data "$3")
  printf 'header = "Authorization: Bearer %s"\n' "$1" |
    curl --silent --show-error --fail-with-body --max-time 30 --config - \
      --header 'Content-Type: application/json' "${body[@]}" "http://127.0.0.1:$local_port$2"
}
# admin <path> [<JSON body>]: the master key's call.
admin() { api "$master_key" "$@"; }
# attempt <command>...: a cleanup step, whose output is dropped; one that fails is named and fails the cell after the rest
# ran.
attempt() {
  "$@" >/dev/null || {
    echo "::error::the cleanup step '$1 ${2-}' failed"
    deletion_failures=$((deletion_failures + 1))
  }
}
# set_table <YAML>: the table in the ConfigMap litellm-keys, replaced whole.
set_table() {
  kubectl --namespace "$namespace" patch configmap litellm-keys --type merge \
    --patch "$(TABLE="$1" yq --null-input --output-format json --indent 0 '{"data": {"keys.yaml": strenv(TABLE)}}')" >/dev/null
}
# start_port_forward <namespace> <log file> <service port>: starts the port-forward to the Service litellm and sets
# forward and local_port once it listens; fails with the log when it ends or does not listen within 30 seconds. The
# forward ends by itself after 30 minutes, longer than the longest cluster part and the key count step on the PC, so a
# killed run that no trap could end leaves no forward on the PC's k3s.
start_port_forward() {
  timeout 30m kubectl --namespace "$1" port-forward service/litellm ":$3" >"$2" 2>&1 &
  forward=$!
  local_port=""
  for _ in $(seq 30); do
    local_port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$2" | head -n 1)"
    [ -z "$local_port" ] || break
    kill -0 "$forward" 2>/dev/null || fail "kubectl port-forward to the Service litellm ended: $(cat "$2")"
    sleep 1
  done
  [ -n "$local_port" ] || fail "kubectl port-forward to the Service litellm did not start within 30 seconds"
}
# litellm_secret_value <key> [<namespace>]: prints the decoded value of a key of the Secret litellm in the namespace (the
# caller's by default).
litellm_secret_value() {
  kubectl --namespace "${2:-$namespace}" get secret litellm -o "jsonpath={.data.$1}" | base64 --decode
}
# read_master_key [<namespace>]: sets master_key to the one of the Secret litellm in the namespace (the caller's by
# default) and masks it.
read_master_key() {
  master_key="$(litellm_secret_value master_key "${1:-}")"
  echo "::add-mask::$master_key"
}
# open_port_forward <log name> [<namespace>]: reads and masks the master key of the Service litellm's namespace (the
# caller's namespace by default) and starts the port-forward to it.
open_port_forward() {
  local litellm_namespace="${2:-$namespace}"
  read_master_key "$litellm_namespace"
  start_port_forward "$litellm_namespace" "$RUNNER_TEMP/$1" \
    "$(kubectl --namespace "$litellm_namespace" get service litellm -o jsonpath='{.spec.ports[0].port}')"
}
