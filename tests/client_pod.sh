# shellcheck shell=bash
# Sourced by the scripts under tests/ that send requests from client Pods, or run writer Pods that only print lines,
# built from CLIENT_POD with CLIENT_IMAGE, or probe a NetworkPolicy's egress from Pods of PROBE_IMAGE.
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

# egress_probe <namespace> <name> <labels as JSON> <target>...: a Pod of PROBE_IMAGE in the namespace with the labels
# tries each host:port target for up to a minute, since a fresh Pod can be refused until the NetworkPolicy controller
# admits its address, and reports a target closed only when the last try failed too; sets probe_log to one line per
# target, and the Pod is deleted.
# shellcheck disable=SC2034 # probe_log is the result the sourcing script reads.
egress_probe() {
  local namespace="$1" name="$2" labels="$3"
  shift 3
  NAME="$name" LABELS="$labels" IMAGE="$PROBE_IMAGE" TARGETS="$*" yq --null-input '
    {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": strenv(NAME), "labels": (strenv(LABELS) | from_yaml)},
     "spec": {"restartPolicy": "Never", "automountServiceAccountToken": false,
       "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"}},
       "containers": [{"name": "probe", "image": strenv(IMAGE),
         "command": ["sh", "-c", "for target; do state=closed; for try in 1 2 3 4 5 6 7 8 9 10 11 12; do if nc -z -w 2 \"${target%:*}\" \"${target##*:}\" 2>/dev/null; then state=open; break; fi; sleep 3; done; echo \"$target $state\"; done", "sh"] + (strenv(TARGETS) | split(" ")),
         "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
    kubectl --namespace "$namespace" create -f -
  kubectl --namespace "$namespace" wait "pod/$name" --for=jsonpath='{.status.phase}'=Succeeded --timeout=5m
  probe_log="$(kubectl --namespace "$namespace" logs "pod/$name")"
  printf '%s\n' "$probe_log"
  kubectl --namespace "$namespace" delete pod "$name" --wait --timeout=2m
}
