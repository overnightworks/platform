# shellcheck shell=bash
# Sourced by the scripts under tests/ that send requests from client Pods, or run writer Pods that only print lines,
# built from CLIENT_POD with CLIENT_IMAGE, probe a NetworkPolicy's egress from Pods of PROBE_IMAGE, or ask questions
# side by side.
# shellcheck source=failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/failure.sh"

# request <namespace> <name> <host> <url> [<curl argument>...]: a client Pod in the namespace asks the URL with
# the host and the further arguments, runs to its end and is deleted; sets status to the statuses it printed
# and exit_code to curl's. With client_report=body, status holds the response bodies instead of the statuses. With
# client_labels, a JSON map, the Pod carries those labels.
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
  if [ -n "${client_labels:-}" ]; then
    client_pod="$(LABELS="$client_labels" yq '.metadata.labels = (strenv(LABELS) | from_yaml)' <<<"$client_pod")"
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
# asks each host:port target up to probe_tries times (12 unless the caller sets it) and reports it closed only when the
# last try failed too. A fresh Pod can be refused, or let through where its policy refuses, until the NetworkPolicy
# controller has set its rules, so the first target, one the Pod reaches if it reaches any, is asked alone and the others
# at once after it; sets probe_log to one "<target> open|closed" line per target in the order given, and the Pod is
# deleted.
egress_probe() {
  local namespace="$1" name="$2" labels="$3"
  shift 3
  NAME="$name" LABELS="$labels" IMAGE="$PROBE_IMAGE" TRIES="${probe_tries:-12}" TARGETS="$*" yq --null-input '
    {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": strenv(NAME), "labels": (strenv(LABELS) | from_yaml)},
     "spec": {"restartPolicy": "Never", "automountServiceAccountToken": false,
       "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"}},
       "containers": [{"name": "probe", "image": strenv(IMAGE),
         "command": ["sh", "-c", "tries=$1; shift; ask() { try=1; until nc -z -w 5 \"${1%:*}\" \"${1##*:}\" 2>/dev/null; do [ \"$try\" -lt \"$tries\" ] || return 1; try=$((try + 1)); sleep 3; done; }; if ask \"$1\"; then echo \"$1 open\"; else echo \"$1 closed\"; fi; shift; asked=; for target; do ask \"$target\" & asked=\"$asked $!\"; done; for question in $asked; do if wait \"$question\"; then echo \"$1 open\"; else echo \"$1 closed\"; fi; shift; done", "sh", strenv(TRIES)] + (strenv(TARGETS) | split(" ")),
         "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
    kubectl --namespace "$namespace" create -f -
  kubectl --namespace "$namespace" wait "pod/$name" --for=jsonpath='{.status.phase}'=Succeeded --timeout=5m
  probe_log="$(kubectl --namespace "$namespace" logs "pod/$name")"
  printf '%s\n' "$probe_log"
  kubectl --namespace "$namespace" delete pod "$name" --wait --timeout=2m
}

# start_question <name> <command>...: the command runs beside the others in a shell of its own, its output in a log.
# end_questions: waits for every started question, prints the logs in the order of the starts and fails, naming them,
# when one did not end with status 0.
question_names=() question_processes=() question_logs=""
start_question() {
  local name="$1"
  shift
  [ -n "$question_logs" ] || question_logs="$(mktemp -d)"
  "$@" >"$question_logs/${#question_names[@]}" 2>&1 &
  question_processes+=("$!")
  question_names+=("$name")
}
end_questions() {
  local index unanswered=()
  for index in "${!question_names[@]}"; do
    wait "${question_processes[index]}" || unanswered+=("${question_names[index]}")
    cat "$question_logs/$index"
  done
  rm -rf "$question_logs"
  question_names=() question_processes=() question_logs=""
  [ "${#unanswered[@]}" -eq 0 ] || fail "the questions that failed: ${unanswered[*]}"
}
