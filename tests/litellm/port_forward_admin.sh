# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # the sourcing cell reads forward, local_port and master_key and sets namespace.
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
# attempt <command>...: a cleanup step; one that fails is named and fails the cell after the rest ran.
attempt() {
  "$@" || {
    echo "::error::the cleanup step '$1 ${2-}' failed"
    deletion_failures=$((deletion_failures + 1))
  }
}
# set_table <YAML>: the table in the ConfigMap litellm-keys, replaced whole.
set_table() {
  kubectl --namespace "$namespace" patch configmap litellm-keys --type merge \
    --patch "$(TABLE="$1" yq --null-input --output-format json --indent 0 '{"data": {"keys.yaml": strenv(TABLE)}}')" >/dev/null
}
# open_port_forward <log name>: reads and masks the master key, starts the port-forward to the Service litellm and sets
# forward and local_port once it listens.
open_port_forward() {
  local service_port forward_log="$RUNNER_TEMP/$1"
  master_key="$(kubectl --namespace "$namespace" get secret litellm -o jsonpath='{.data.master_key}' | base64 --decode)"
  echo "::add-mask::$master_key"
  service_port="$(kubectl --namespace "$namespace" get service litellm -o jsonpath='{.spec.ports[0].port}')"
  kubectl --namespace "$namespace" port-forward service/litellm ":$service_port" >"$forward_log" 2>&1 &
  forward=$!
  for _ in $(seq 30); do grep -q '^Forwarding from 127.0.0.1:' "$forward_log" && break; sleep 1; done
  local_port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$forward_log" | head -n 1)"
  [ -n "$local_port" ] || fail "kubectl port-forward to the Service litellm did not start"
}
