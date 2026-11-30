# shellcheck shell=bash
# Sourced by the scripts under tests/ that send requests from client Pods, or run writer Pods that only print lines,
# built from CLIENT_POD with CLIENT_IMAGE.
# shellcheck source=failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/failure.sh"

# request <namespace> <name> <host> <url> [<curl argument>...]: a client Pod in the namespace asks the URL with
# the host and the further arguments, runs to its end and is deleted; sets status to the statuses it printed
# and exit_code to curl's. With client_report=body, status holds the response bodies instead of the statuses.
# shellcheck disable=SC2034 # status and exit_code are the results the sourcing script reads.
request() {
  local namespace="$1" name="$2" host="$3" url="$4" client_pod
  shift 4
  client_pod="${CLIENT_POD//@IMAGE@/${CLIENT_IMAGE}}"
  client_pod="${client_pod//@NAME@/${name}}"
  client_pod="${client_pod//@HOST@/${host}}"
  client_pod="${client_pod//@URL@/${url}}"
  if [ "${client_report:-status}" = body ]; then
    client_pod="$(yq '.spec.containers[0].args |= map(select(. != "--output" and . != "/dev/null" and . != "--write-out" and . != "%{http_code}"))' <<<"$client_pod")"
  fi
  if [ "$#" -gt 0 ]; then
    client_pod="$(CURL_ARGUMENTS="$(printf '%s\n' "$@")" yq '.spec.containers[0].args += (strenv(CURL_ARGUMENTS) | split("\n"))' <<<"$client_pod")"
  fi
  printf '%s\n' "$client_pod" | kubectl -n "$namespace" create -f -
  kubectl -n "$namespace" wait "pod/$name" --timeout=2m \
    --for=jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}' || {
    kubectl -n "$namespace" describe "pod/$name"
    fail "the client Pod $name in $namespace did not run to its end"
  }
  exit_code="$(kubectl -n "$namespace" get "pod/$name" -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}')"
  status="$(kubectl -n "$namespace" logs "pod/$name")"
  kubectl -n "$namespace" delete pod "$name" --wait --timeout=2m
}

# request_body <namespace> <name> <host> <url> [<curl argument>...]: request, with status holding what the URL answered.
request_body() { client_report=body request "$@"; }

# writer_pod <namespace> <name> <lines>: creates a Pod from CLIENT_POD that prints the lines once and then sleeps, so
# that Alloy ships them to Loki; sets writer_container to the name of its container.
# shellcheck disable=SC2034 # writer_container is the result the sourcing script reads.
writer_pod() {
  local namespace="$1" name="$2" manifest
  manifest="${CLIENT_POD//@IMAGE@/${CLIENT_IMAGE}}"
  manifest="${manifest//@NAME@/${name}}"
  manifest="$(LINES="$3" yq '.spec.containers[0].command = ["sh", "-c"]
    | .spec.containers[0].args = ["printf \"%s\\n\" \"$LINES\"; sleep 600"]
    | .spec.containers[0].env = [{"name": "LINES", "value": strenv(LINES)}]' <<<"$manifest")"
  writer_container="$(yq '.spec.containers[0].name' <<<"$manifest")"
  kubectl -n "$namespace" create -f - <<<"$manifest"
}
