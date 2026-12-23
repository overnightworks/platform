#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"

# The label every client Pod of the cell carries, by which the exit trap removes those a failed question left.
pod_label_key=platform/client-of pod_label_value=backchannel-cell
client_labels="{\"$pod_label_key\": \"$pod_label_value\"}"
logs="$(mktemp -d)"
remove_client_pods() {
  local cell_status=$? namespace
  # A question still asking would create its Pod after the deletion.
  wait || true
  for namespace in "$TUNNEL_NAMESPACE" "$SONGMAKER_NAMESPACE"; do
    delete_object --namespace "$namespace" delete pod --selector "$pod_label_key=$pod_label_value" \
      --ignore-not-found --wait --timeout=2m
  done
  rm -rf "$logs"
  end_deletions "$cell_status"
}
trap remove_client_pods EXIT

web_port="$(kubectl --namespace traefik get service traefik -o jsonpath='{.spec.ports[?(@.name=="web")].port}')"
traefik_origin="http://traefik.traefik.svc:${web_port}"
backchannel_path=/auth/backchannel-logout

# The paths that name the back-channel route once Traefik has cleaned and decoded them, the ones that end the name with
# whitespace, a control character or a path parameter, which an app's router may strip or ignore, and the ones the
# entrypoint refuses because they carry an encoded slash or backslash. The groups print one line each.
cleaned_paths=("$backchannel_path" "$backchannel_path/" "$backchannel_path?logout_token=x" "$backchannel_path/?logout_token=x"
  /AUTH/Backchannel-Logout "/$backchannel_path" /auth//backchannel-logout /x/../auth/backchannel-logout
  /./auth/backchannel-logout /%61uth/backchannel-logout "/x/..;y$backchannel_path" "/.;y$backchannel_path"
  "/;y$backchannel_path")
ended_paths=("$backchannel_path%0A" "$backchannel_path%0D%0A" "$backchannel_path%0D" "$backchannel_path%20" "$backchannel_path%09"
  "$backchannel_path%0B" "$backchannel_path%0C" "$backchannel_path%0A/x" "${backchannel_path^^}%0A" "$backchannel_path/%0A")
parameter_paths=("$backchannel_path;a=b" "$backchannel_path;" "$backchannel_path;a=b?x=1")
refused_paths=("${cleaned_paths[@]}" "${ended_paths[@]}" "${parameter_paths[@]}")
encoded_paths=(/auth%2Fbackchannel-logout /auth%2fbackchannel-logout "$backchannel_path%2F" /auth%5Cbackchannel-logout
  "$backchannel_path%00" "$backchannel_path%3B")
# The neighbours the rule must leave to the app, so a rule that matches by prefix or without its anchors turns red.
neighbour_paths=("$backchannel_path-x" "$backchannel_path/x" /oauth/backchannel-logout /x/auth/backchannel-logout /auth/start)
# What Traefik's own router answers: the status of noop@internal and no body.
refusal="418 0"

mapfile -t routed_hosts < <(kubectl get ingresses -A \
  -o jsonpath='{range .items[*]}{range .spec.rules[*]}{.host}{"\n"}{end}{end}' | sort -u | grep -v '^$' || true)
[ "${#routed_hosts[@]}" -gt 0 ] || fail "no Ingress routes a host"
echo "the Ingresses route ${routed_hosts[*]}"

# ask <name> <host> <method> <path>...: a Pod in the tunnel's namespace sends the method to Traefik with the host for
# each path as written, dot segments and doubled slashes kept; sets answers to one "<status> <body bytes>" line per path.
ask() {
  local name="$1" host="$2" method="$3" joined data=()
  shift 3
  joined="$(
    IFS=,
    printf '%s' "$*"
  )"
  [ "$method" != POST ] || data=(--data logout_token=malformed)
  request "$TUNNEL_NAMESPACE" "$name" "$host" "$traefik_origin{$joined}" --path-as-is \
    --write-out '%{http_code} %{size_download}\n' "${data[@]}"
  [ "$exit_code" = 0 ] || fail "the Pod $name ended with curl's exit code $exit_code"
  mapfile -t answers <<<"$status"
  [ "${#answers[@]}" = "$#" ] || fail "the Pod $name printed ${#answers[@]} answers for $# paths"
}

# Traefik's own 404 for the control path, from a host nothing routes.
ask backchannel-unrouted "$UNROUTED_HOST" GET /
traefik_not_found="${answers[0]}"
[[ $traefik_not_found == "404 "* ]] || fail "Traefik answered '$traefik_not_found' for $UNROUTED_HOST/, not 404"

# answered_by_traefik <host> <method>: the answers to the last ask are Traefik's for every path of the back-channel
# route. A mismatch is printed and returned.
answered_by_traefik() {
  local host="$1" method="$2" index offset="${#refused_paths[@]}"
  for index in "${!refused_paths[@]}"; do
    [ "${answers[index]}" = "$refusal" ] || {
      echo "$method ${refused_paths[index]} with the host $host got '${answers[index]}', not '$refusal'"
      return 1
    }
  done
  for index in "${!encoded_paths[@]}"; do
    [[ ${answers[offset + index]} == "400 "* || ${answers[offset + index]} == "$traefik_not_found" ]] || {
      echo "$method ${encoded_paths[index]} with the host $host got '${answers[offset + index]}', neither 400 nor Traefik's 404"
      return 1
    }
  done
}

# refused_on <host> <control path> <round> <method>: the method gets Traefik's answer for every path of the route and,
# by GET, the control path, which the host's Ingress routes, and the neighbouring paths still reach the app, that is get
# neither the refusal nor a 5xx. The round only names the Pods.
refused_on() {
  local host="$1" control_path="$2" name="backchannel-${1//./-}-$3-${4,,}" method="$4" offset index
  local kept_paths=() kept_answers
  [ "$method" != GET ] || kept_paths=("$control_path" "${neighbour_paths[@]}")
  ask "$name" "$host" "$method" "${refused_paths[@]}" "${encoded_paths[@]}" "${kept_paths[@]}"
  answered_by_traefik "$host" "$method" || return 1
  [ "$method" = GET ] || return 0
  offset=$((${#refused_paths[@]} + ${#encoded_paths[@]}))
  kept_answers=("${answers[@]:offset}")
  for index in "${!kept_paths[@]}"; do
    [ "${kept_answers[index]}" != "$refusal" ] && [[ ${kept_answers[index]} != 5* ]] || {
      echo "GET ${kept_paths[index]} with the host $host got '${kept_answers[index]}', which is the refusal or a server error"
      return 1
    }
  done
  [ "${kept_answers[0]}" != "$traefik_not_found" ] || {
    echo "GET $control_path with the host $host got '${kept_answers[0]}', which is not an app's answer"
    return 1
  }
}

# start_question <name> <command>...: the command runs beside the others in a shell of its own, its output in a log.
# end_questions: waits for every started question, prints the logs in the order of the starts and fails, naming them,
# when one did not end with status 0.
question_names=() question_processes=()
start_question() {
  local name="$1"
  shift
  "$@" >"$logs/${#question_names[@]}" 2>&1 &
  question_processes+=("$!")
  question_names+=("$name")
}
end_questions() {
  local index unanswered=()
  for index in "${!question_names[@]}"; do
    wait "${question_processes[index]}" || unanswered+=("${question_names[index]}")
    cat "$logs/$index"
  done
  question_names=() question_processes=()
  [ "${#unanswered[@]}" -eq 0 ] || fail "the questions that failed: ${unanswered[*]}"
}

prove_hosts() {
  local round="$1" host control_path method description
  local -A control_paths=()
  for host in "${routed_hosts[@]}"; do
    control_path="$(kubectl get ingresses -A -o jsonpath="{range .items[*]}{range .spec.rules[?(@.host==\"$host\")]}{.http.paths[0].path}{\"\n\"}{end}{end}" | head -n 1)"
    control_paths[$host]="$control_path"
    for method in POST GET; do
      description="Traefik refuses the back-channel route on $host by $method"
      [ "$method" != GET ] || description+=" and routes $control_path"
      start_question "$method $host" until_true 120 "$description" \
        refused_on "$host" "$control_path" "$round" "$method"
    done
  done
  end_questions
  for host in "${routed_hosts[@]}"; do
    control_path="${control_paths[$host]}"
    echo "a Pod in $TUNNEL_NAMESPACE gets Traefik's answer with the host $host, by POST and GET, for the cleaned or decoded spellings ${cleaned_paths[*]}"
    echo "a Pod in $TUNNEL_NAMESPACE gets Traefik's answer with the host $host, by POST and GET, for the spellings ended by whitespace or a control character ${ended_paths[*]}"
    echo "a Pod in $TUNNEL_NAMESPACE gets Traefik's answer with the host $host, by POST and GET, for the spellings ended by a path parameter ${parameter_paths[*]}"
    echo "a Pod in $TUNNEL_NAMESPACE gets 400 or Traefik's 404 with the host $host, by POST and GET, for the spellings the entrypoint refuses ${encoded_paths[*]}"
    echo "a Pod in $TUNNEL_NAMESPACE gets no refusal with the host $host for ${#neighbour_paths[@]} neighbouring paths, the app's answer for $control_path and, on a host that routes Exact paths, Traefik's 404 for the others"
  done
}

# A host nothing routes gets the refusal too, since the rule names no host.
refused_on_the_unrouted_host() {
  local index
  ask backchannel-unrouted-paths "$UNROUTED_HOST" POST "${refused_paths[@]}"
  for index in "${!refused_paths[@]}"; do
    [ "${answers[index]}" = "$refusal" ] ||
      fail "POST ${refused_paths[index]} with the host $UNROUTED_HOST got '${answers[index]}', not '$refusal'"
  done
  echo "a Pod in $TUNNEL_NAMESPACE gets Traefik's answer for the back-channel route with the host $UNROUTED_HOST that nothing routes"
}

start_question "POST $UNROUTED_HOST" refused_on_the_unrouted_host
prove_hosts first

# Keycloak's call goes to the Service and never passes Traefik: songmaker's web answers it by its own rule.
manifest=apps/songmaker/web.yaml
service_name="$(yq 'select(.kind == "Service") | .metadata.name' "$manifest")"
service_port="$(yq 'select(.kind == "Service") | .spec.ports[0].port' "$manifest")"
service_host="$service_name.$SONGMAKER_NAMESPACE.svc:$service_port"
service_url="http://$service_name.$SONGMAKER_NAMESPACE.svc.cluster.local:$service_port$backchannel_path"
request "$SONGMAKER_NAMESPACE" backchannel-in-namespace "$service_host" "$service_url" --data logout_token=malformed
[ "$status" = 400 ] || fail "a Pod in $SONGMAKER_NAMESPACE got '$status' from the Service $service_name for the malformed logout, not 400"
echo "a Pod in $SONGMAKER_NAMESPACE gets 400 from the Service $service_name for the malformed logout, so the route is untouched"

# The routers come from files the pod reads at its start, so a new pod must hold the rule as well.
kubectl --namespace traefik rollout restart deployment/traefik
kubectl --namespace traefik rollout status deployment/traefik --timeout=3m
prove_hosts restarted
