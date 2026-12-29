# shellcheck shell=bash
# Sourced by the scripts under tests/ that send requests from client Pods, or run Pods with a shell script of their own,
# built from CLIENT_POD with CLIENT_IMAGE, probe a NetworkPolicy's egress from Pods of PROBE_IMAGE and judge what it
# leaves out, read from manifests where a workload's Pod sends, or ask questions side by side.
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

# shell_pod <namespace> <name> <script> [<argument>...]: creates a Pod from CLIENT_POD that runs the script in sh with
# the arguments as its positional parameters.
shell_pod() {
  local namespace="$1" name="$2" manifest
  manifest="${CLIENT_POD//@IMAGE@/${CLIENT_IMAGE}}"
  manifest="${manifest//@NAME@/${name}}"
  manifest="$(SCRIPT="$3" yq '.spec.containers[0].command = ["sh", "-c"]
    | .spec.containers[0].args = [strenv(SCRIPT), "sh"]' <<<"$manifest")"
  shift 3
  local argument
  for argument; do
    manifest="$(ARGUMENT="$argument" yq '.spec.containers[0].args += [strenv(ARGUMENT)]' <<<"$manifest")"
  done
  kubectl -n "$namespace" create -f - <<<"$manifest"
}

# writer_pod <namespace> <name> <lines>: creates a Pod from CLIENT_POD that prints the lines once and then sleeps, so
# that Alloy ships them to Loki; sets writer_container to the name of its container.
writer_pod() {
  shell_pod "$1" "$2" 'printf "%s\n" "$1"; sleep 600' "$3"
  writer_container="$(kubectl -n "$1" get pod "$2" -o jsonpath='{.spec.containers[0].name}')"
}

# traefik_web_origin: the URL of Traefik's web port as a Pod reaches it.
traefik_web_origin() {
  echo "http://traefik.traefik.svc:$(kubectl --namespace traefik get service traefik -o jsonpath='{.spec.ports[?(@.name=="web")].port}')"
}

# The shell text of a probe Pod, which asks every host:port argument at once and prints one "<target> open|closed" line
# per argument in the order given. A target marked with a leading "!" is one the Pod must not reach, and its line carries
# no mark. A fresh Pod can be refused, or let through where its policy refuses, until the NetworkPolicy controller has
# set its rules, and an answer from an allowed target does not show that it has. So an allowed target is asked until it
# answers, at most twelve times, and a marked one until it is closed, for at most 60 seconds, and must then stay closed on
# three more tries; one that never closes, or opens again, is open.
egress_questions='ask() { nc -z -w 5 "${1%:*}" "${1##*:}" 2>/dev/null; }
answers() {
  try=1
  until ask "$1"; do
    [ "$try" -lt 12 ] || return 1
    try=$((try + 1))
    sleep 3
  done
}
stays_closed() {
  deadline=$(($(date +%s) + 60))
  while ask "$1"; do
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 3
  done
  for again in 1 2 3; do
    sleep 2
    if ask "$1"; then return 1; fi
  done
}
open() {
  case $1 in
    "!"*) if stays_closed "${1#?}"; then return 1; fi ;;
    *) answers "$1" ;;
  esac
}
asked=
for target; do
  open "$target" &
  asked="$asked $!"
done
for question in $asked; do
  if wait "$question"; then echo "${1#!} open"; else echo "${1#!} closed"; fi
  shift
done'

# egress_probe <namespace> <name> <labels as JSON> [!]<target>...: a Pod of PROBE_IMAGE in the namespace with the labels
# runs egress_questions on the host:port targets, those it must not reach marked with "!"; a Pod that no policy holds
# marks none. Sets probe_log to the Pod's lines, and the Pod is deleted.
egress_probe() {
  local namespace="$1" name="$2" labels="$3"
  shift 3
  NAME="$name" LABELS="$labels" IMAGE="$PROBE_IMAGE" SCRIPT="$egress_questions" TARGETS="$*" yq --null-input '
    {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": strenv(NAME), "labels": (strenv(LABELS) | from_yaml)},
     "spec": {"restartPolicy": "Never", "automountServiceAccountToken": false,
       "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"}},
       "containers": [{"name": "probe", "image": strenv(IMAGE),
         "command": ["sh", "-c", strenv(SCRIPT), "sh"] + (strenv(TARGETS) | split(" ")),
         "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
    kubectl --namespace "$namespace" create -f -
  kubectl --namespace "$namespace" wait "pod/$name" --for=jsonpath='{.status.phase}'=Succeeded --timeout=5m
  probe_log="$(kubectl --namespace "$namespace" logs "pod/$name")"
  printf '%s\n' "$probe_log"
  kubectl --namespace "$namespace" delete pod "$name" --wait --timeout=2m
}

# private_listener <namespace>: the Pod private-listener of PROBE_IMAGE listens on 443 at its Pod address, which the
# cluster's range puts inside a range the NetworkPolicy public-https excepts, so only that exception can refuse a Pod
# that takes the policy; sets listener_target. The caller deletes the Pod. Pod Security restricted admits the sysctl that
# lets uid 65534 bind 443.
private_listener() {
  local namespace="$1"
  IMAGE="$PROBE_IMAGE" yq --null-input '
    {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "private-listener"},
     "spec": {"automountServiceAccountToken": false,
       "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"},
         "sysctls": [{"name": "net.ipv4.ip_unprivileged_port_start", "value": "0"}]},
       "containers": [{"name": "listener", "image": strenv(IMAGE),
         "command": ["sh", "-c", "while true; do nc -l -p 443 >/dev/null 2>&1; done"],
         "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
    kubectl --namespace "$namespace" create -f -
  kubectl --namespace "$namespace" wait pod/private-listener --for=condition=Ready --timeout=2m
  listener_target="$(kubectl --namespace "$namespace" get pod private-listener -o jsonpath='{.status.podIP}'):443"
}

# internet_rules_exclude_the_refused_ranges <namespace>: every rule of any NetworkPolicy of the namespace that opens the
# internet excludes the private ranges, the shared (carrier-grade NAT) range, loopback and the link-local range, where
# the node, the PC's network and the cloud's metadata service sit; the namespace holds at least one such rule.
internet_rules_exclude_the_refused_ranges() {
  local namespace="$1" range rules
  local refused_ranges=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16)
  rules="$(kubectl --namespace "$namespace" get networkpolicy -o json |
    jq --compact-output '[.items[].spec.egress[]?.to[]?.ipBlock | select(.cidr == "0.0.0.0/0") | (.except // [])]')"
  for range in "${refused_ranges[@]}"; do
    jq --exit-status --arg range "$range" 'length > 0 and all(.[]; index($range))' <<<"$rules" >/dev/null ||
      fail "a rule of a policy of $namespace for the internet does not exclude $range: $rules"
  done
  echo "the egress to the internet of the policies of $namespace excludes ${refused_ranges[*]}"
}

# egress_policies_of <Deployment>: reads manifests on stdin; the names, sorted, of the NetworkPolicies among them whose
# egress rules hold a Pod of the Deployment's template by the labels their selectors ask. Policies add up, so these are
# all that say where the Pod sends. A selector by expressions counts as holding it.
egress_policies_of() {
  local manifests labels
  manifests="$(cat)"
  labels="$(NAME="$1" yq --no-doc 'select(.kind == "Deployment" and .metadata.name == strenv(NAME))
    | .spec.template.metadata.labels | to_entries | .[] | .key + "=" + .value' <<<"$manifests")"
  LABELS="$labels" yq --no-doc 'select(.kind == "NetworkPolicy" and ((.spec.egress // []) | length) > 0)
    | select((((.spec.podSelector.matchLabels // {}) | to_entries | map(.key + "=" + .value))
      - (strenv(LABELS) | split("\n")) | length) == 0)
    | .metadata.name' <<<"$manifests" | sort
}

# destinations_of <NetworkPolicy>: reads manifests on stdin; the destinations of the policy's egress rules, one list per
# rule, each as namespace/pod label values or ipBlock-with-except; a rule without `to` shows as an empty list.
destinations_of() {
  local destination='if has("ipBlock") then (if (.ipBlock.except // []) | length > 0 then "ipBlock-with-except" else "ipBlock-without-except" end) else (.namespaceSelector.matchLabels["kubernetes.io/metadata.name"] // "-") + "/" + ((.podSelector.matchLabels // {}) | to_entries | .[0].value // "-") end'
  POLICY="$1" yq --no-doc -o=json -I=0 "select(.kind == \"NetworkPolicy\" and .metadata.name == strenv(POLICY)) | .spec.egress | map(.to | map($destination))"
}

# start_question <name> <command>...: the command runs beside the others in a shell of its own, its output in a log.
# end_questions: waits for every started question, prints the logs in the order of the starts and returns 1, naming them,
# when one did not end with status 0; it does not exit, so that a cell's exit trap goes on to its deletions.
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
  [ "${#unanswered[@]}" -eq 0 ] || (fail "the questions that failed: ${unanswered[*]}")
}
