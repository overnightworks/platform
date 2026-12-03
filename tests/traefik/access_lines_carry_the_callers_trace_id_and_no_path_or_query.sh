#!/usr/bin/env bash
# Proves docs/personal-data.md PD-13 and PD-14: a request through the ingress or the LiteLLM front leaves one JSON access
# line that holds the caller's trace id, or a new one the backend shares, and no path, query, header beyond the
# ingress's client address or field beyond the allowlists PD-13 and PD-14 name; sampled traceparents
# leave the ingress Ready and without a warning; every line of both pods' logs is JSON. Prints names and outcomes,
# never a log line. Needs TRACE_NAMESPACE (the throwaway namespace of the backend), TUNNEL_NAMESPACE, UNROUTED_HOST,
# LITELLM_NAMESPACE, FRONT_CALLER_NAMESPACE (a namespace the front admits), ROUTED_APP_MANIFEST (the app the ingress
# routes) and PROBE_IMAGE.
set -Eeuo pipefail
# A command that fails without a proof's own message still names itself, so no exit ends the cell silently.
trap 'echo "::error::the command \`$BASH_COMMAND\` ended with a failure at line $LINENO"' ERR
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"

ingress_values=infrastructure/traefik/values.yaml
front_static=infrastructure/litellm/front-traefik.yml
run="$RANDOM$RANDOM"
backend_host=trace-join.invalid
cleanup() {
  local cell_status=$?
  delete_object delete namespace --ignore-not-found --wait --timeout=2m "$TRACE_NAMESPACE"
  end_deletions "$cell_status"
}
trap 'cleanup' EXIT

# The fields PD-13 and PD-14 name, and the one header the ingress keeps, as the allowlists the lines may hold; the
# static configurations must keep exactly these names, so a widened configuration fails here and does not widen the cell.
# The logger adds level, msg and time to every line.
logger_fields='["level","msg","time"]'
ingress_names='["StartUTC","RequestMethod","RouterName","ServiceName","DownstreamStatus","Duration","trace_id","span_id"]'
ingress_header=Cf-Connecting-Ip
front_names='["StartUTC","ClientHost","RequestMethod","RouterName","ServiceName","DownstreamStatus","OriginStatus","Duration","OriginDuration","trace_id","span_id"]'
allowed_ingress_fields="$(jq --compact-output --arg header "request_$ingress_header" '. + [$header] + '"$logger_fields" <<<"$ingress_names")"
allowed_front_fields="$(jq --compact-output '. + '"$logger_fields" <<<"$front_names")"
address_field="request_$ingress_header"
configured_keys() { yq --output-format json --indent 0 "$1 | keys | sort" "$2"; }
same_set() { [ "$(jq --compact-output 'sort' <<<"$1")" = "$(jq --compact-output 'sort' <<<"$2")" ]; }
same_set "$(configured_keys .accessLog.fields.names "$ingress_values")" "$ingress_names" ||
  fail "$ingress_values keeps access line fields other than those PD-13 names"
same_set "$(configured_keys .accessLog.fields.headers.names "$ingress_values")" "[\"$ingress_header\"]" ||
  fail "$ingress_values keeps headers other than $ingress_header"
same_set "$(configured_keys .tracing.otlp "$ingress_values")" '["enabled"]' ||
  fail "$ingress_values configures the tracing exporter beyond enabled, so its spans may leave the pod (PD-13)"
# The render is what runs: no flag or variable may point the exporter away from the pod's loopback.
rendered_traefik() {
  yq "select(.kind == \"Deployment\" and .metadata.name == \"traefik\") | .spec.template.spec.containers[] | select(.name == \"traefik\") | $1" \
    infrastructure/traefik/rendered.yaml
}
[ "$(rendered_traefik .name)" = traefik ] ||
  fail "the rendered ingress has no Deployment traefik with a container traefik, so its PD-13 limits would check nothing"
[ -z "$(rendered_traefik '(.args // [])[] | select(test("^--tracing\\.otlp\\."))')" ] ||
  fail "the rendered ingress sets a tracing.otlp flag beyond --tracing.otlp=true, so its spans may leave the pod (PD-13)"
[ -z "$(rendered_traefik '(.env // [])[].name | select(test("^OTEL_"))')" ] ||
  fail "the rendered ingress sets an OTEL_ variable, so its spans may leave the pod (PD-13)"
same_set "$(configured_keys .accessLog.fields.names "$front_static")" "$front_names" ||
  fail "$front_static keeps access line fields other than those PD-14 names"
[ "$(yq '.accessLog.fields.headers.names // {} | length' "$front_static")" = 0 ] ||
  fail "$front_static keeps a header in its access line"
refused_router=backchannel-logout-refused
[ "$(yq ".providers.file.content.http.routers | has(\"$refused_router\")" "$ingress_values")" = true ] ||
  fail "$ingress_values declares no router $refused_router"

deployment_container() {
  kubectl --namespace "$1" get deployment "$2" -o jsonpath='{.spec.template.spec.containers[0].name}'
}
for deployment in "traefik traefik" "$LITELLM_NAMESPACE litellm-front"; do
  # shellcheck disable=SC2086 # the pair is the namespace and the deployment
  set -- $deployment
  kubectl --namespace "$1" rollout status "deployment/$2" --timeout=3m
done

# --- the throwaway backend: busybox's httpd, whose CGI script logs the traceparent each request brings ---------------
kubectl create namespace "$TRACE_NAMESPACE"
kubectl label namespace "$TRACE_NAMESPACE" pod-security.kubernetes.io/enforce=restricted
manifest="$(cat <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: backend
  labels: {app: backend}
spec:
  automountServiceAccountToken: false
  enableServiceLinks: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 65534
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: httpd
      image: "@IMAGE@"
      command: [sh, -c]
      args:
        - |
          mkdir -p /www/cgi-bin
          cat > /www/cgi-bin/echo <<'CGI'
          #!/bin/sh
          echo "request ${QUERY_STRING} traceparent ${HTTP_TRACEPARENT:-none}" >&2
          printf 'Content-Type: text/plain\r\n\r\nok\n'
          CGI
          chmod +x /www/cgi-bin/echo
          exec httpd -f -p 8080 -h /www
      ports:
        - {name: http, containerPort: 8080}
      readinessProbe:
        httpGet: {path: "/cgi-bin/echo?probe=readiness", port: http}
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities: {drop: [ALL]}
      volumeMounts:
        - {name: www, mountPath: /www}
  volumes:
    - {name: www, emptyDir: {}}
---
apiVersion: v1
kind: Service
metadata:
  name: backend
spec:
  selector: {app: backend}
  ports:
    - {name: http, port: 8080, targetPort: http}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: backend
spec:
  ingressClassName: traefik
  rules:
    - host: "@HOST@"
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: backend
                port: {number: 8080}
YAML
)"
manifest="${manifest//@IMAGE@/$PROBE_IMAGE}"
manifest="${manifest//@HOST@/$backend_host}"
kubectl --namespace "$TRACE_NAMESPACE" apply -f - <<<"$manifest"
kubectl --namespace "$TRACE_NAMESPACE" wait pod/backend --for=condition=Ready --timeout=3m

web_port="$(kubectl --namespace traefik get service traefik -o jsonpath='{.spec.ports[?(@.name=="web")].port}')"
ingress_origin="http://traefik.traefik.svc:${web_port}"
front_port="$(kubectl --namespace "$LITELLM_NAMESPACE" get service litellm-front -o jsonpath='{.spec.ports[0].port}')"
front_origin="http://litellm-front.$LITELLM_NAMESPACE.svc.cluster.local:$front_port"
counter=0

# --- helpers ----------------------------------------------------------------------------------------------------------
# send <namespace> <host> <url> [<curl argument>...]: a client Pod asks the URL; sets status to the HTTP status.
send() {
  local namespace="$1" host="$2" url="$3"
  shift 3
  counter=$((counter + 1))
  request "$namespace" "access-client-$run-$counter" "$host" "$url" "$@"
  [ "$exit_code" = 0 ] || fail "the request ended with curl's exit code $exit_code"
}

# lines_where <log> <jq condition> [<jq argument>...]: the JSON lines of the log that the condition selects.
lines_where() {
  local log_text="$1" condition="$2"
  shift 2
  jq --raw-input --compact-output "$@" "fromjson? | select($condition)" <<<"$log_text"
}

# wait_for_line <namespace> <deployment> <what the line is> <jq condition> [<jq argument>...]: the pod's log holds exactly
# one line the condition selects, which the cell reads in line, with the log it read in log. Lines are written when the
# response ends, so the line may follow the answer by a moment.
wait_namespace="" wait_deployment="" wait_condition="" wait_arguments=()
line="" log=""
one_line_selected() {
  local selected
  log="$(kubectl --namespace "$wait_namespace" logs "deployment/$wait_deployment" \
    --container "$(deployment_container "$wait_namespace" "$wait_deployment")")"
  selected="$(lines_where "$log" "$wait_condition" "${wait_arguments[@]}")"
  [ -n "$selected" ] && [ "$(wc -l <<<"$selected")" = 1 ] && line="$selected"
}
wait_for_line() {
  local what="$3"
  wait_namespace="$1" wait_deployment="$2" wait_condition="$4"
  shift 4
  wait_arguments=("$@")
  until_true 60 "the $wait_deployment log holds one line $what" one_line_selected
}

# assert_line_fields <allowed fields as JSON> <path text>: the line in line holds no field beyond the allowed ones and
# not the path.
assert_line_fields() {
  local extra
  extra="$(jq --raw-output --argjson allowed "$1" 'keys - $allowed | join(" ")' <<<"$line")"
  [ -z "$extra" ] || fail "the line holds the fields '$extra' beyond the allowlist"
  [[ $line != *"$2"* ]] || fail "the line holds the path $2"
}

# assert_absent <log> <value>...: none of the values stands anywhere in the log.
assert_absent() {
  local log_text="$1" value
  shift
  for value in "$@"; do
    ! grep --quiet --fixed-strings -- "$value" <<<"$log_text" || fail "the log holds a value that no line may hold: $value"
  done
}

# assert_status_and_duration: the line in line holds the status the client got and a duration.
assert_status_and_duration() {
  jq --exit-status --argjson status "$status" '.DownstreamStatus == $status and (.Duration | type) == "number"' \
    <<<"$line" >/dev/null || fail "the line holds a status other than $status or no duration"
}

# backend_traceparent <marker>: sets received to the traceparent the backend got for the request with the marker.
received=""
backend_received() {
  received="$(kubectl --namespace "$TRACE_NAMESPACE" logs pod/backend |
    sed -n "s/^request marker=$1 traceparent //p")"
  [ -n "$received" ]
}
backend_traceparent() { until_true 60 "the backend logs the request $1" backend_received "$1"; }

# The pods answer once Traefik has read the Ingress: its own 404 comes before.
warm_up() {
  send "$TUNNEL_NAMESPACE" "$backend_host" "$ingress_origin/cgi-bin/echo?marker=warm-$run-$counter"
  [ "$status" = 200 ]
}
until_true 60 "Traefik routes $backend_host to the backend" warm_up

# --- 1. an unsampled traceparent, a query marker, a client address and headers, through the ingress -------------------
trace_id="$(openssl rand -hex 16)"
path_marker="path-$run"
query_marker="query-$run"
header_marker="header-$run"
forwarded_address=198.51.100.9
client_address=203.0.113.7
send "$TUNNEL_NAMESPACE" "$backend_host" "$ingress_origin/cgi-bin/echo/$path_marker?marker=$query_marker" \
  --header "traceparent: 00-$trace_id-$(openssl rand -hex 8)-00" --header "Cf-Connecting-Ip: $client_address" \
  --header "X-Forwarded-For: $forwarded_address" --header "X-Probe: $header_marker"
[ "$status" = 200 ] || fail "the backend answered $status through the ingress"
wait_for_line traefik traefik "with the sent trace id" 'has("DownstreamStatus") and .trace_id == $trace_id' \
  --arg trace_id "$trace_id"
assert_line_fields "$allowed_ingress_fields" "$path_marker"
assert_status_and_duration
# The Kubernetes Ingress provider names a router <entrypoint>-<namespace>-<ingress>-<host>@kubernetes.
router_in_namespace='(.RouterName // "" | endswith("@kubernetes") and contains("-" + $namespace + "-"))'
# line_shape: the key names and the route of the line in line, never a value of personal data.
line_shape() { jq --raw-output '"keys: \(keys | join(" ")), RouterName: \(.RouterName // "none")"' <<<"$line"; }
jq --exit-status --arg address "$client_address" --arg field "$address_field" '.[$field] == $address' <<<"$line" >/dev/null ||
  fail "the ingress line lacks the sent address as $address_field; $(line_shape)"
jq --exit-status --arg namespace "$TRACE_NAMESPACE" "$router_in_namespace" <<<"$line" >/dev/null ||
  fail "the ingress line names no route of the backend's namespace; $(line_shape)"
assert_absent "$log" "$query_marker" "$header_marker" "$forwarded_address"
backend_traceparent "$query_marker"
[[ $received == 00-"$trace_id"-*-00 ]] || fail "the backend got a traceparent that does not keep the sent trace id and its flag 00"
echo "the ingress line holds the sent trace id, status, duration, route and address, and no path, query, forwarded chain or other header, and the backend got the same trace id"

# --- 2. a request with no traceparent to hopin: the trace id of the ingress line stands in hopin's line -----------------
app_ingress="$(yq 'select(.kind == "Ingress")' "$ROUTED_APP_MANIFEST")"
app_namespace="$(yq '.metadata.namespace' <<<"$app_ingress")"
app_host="$(yq '.spec.rules[0].host' <<<"$app_ingress")"
app_deployment="$(yq 'select(.kind == "Deployment") | .metadata.name' "$ROUTED_APP_MANIFEST")"
app_health_path="$(yq 'select(.kind == "Deployment") | .spec.template.spec.containers[0].readinessProbe.httpGet.path' \
  "$ROUTED_APP_MANIFEST")"
since="$(date --utc +%Y-%m-%dT%H:%M:%S)"
send "$TUNNEL_NAMESPACE" "$app_host" "$ingress_origin$app_health_path"
[ "$status" = 200 ] || fail "$app_host answered $status through the ingress"
wait_for_line traefik traefik "for the request to $app_host" \
  "has(\"DownstreamStatus\") and $router_in_namespace and .StartUTC >= \$since" \
  --arg namespace "$app_namespace" --arg since "$since"
jq --exit-status 'has("trace_id") and (has($field) | not)' --arg field "$address_field" <<<"$line" >/dev/null ||
  fail "the line of a request with no traceparent and no Cf-Connecting-Ip holds no trace id, or holds an address"
app_trace_id="$(jq --raw-output '.trace_id' <<<"$line")"
wait_for_line "$app_namespace" "$app_deployment" "of the app with the ingress's trace id" '.event == "request.ended" and .trace_id == $trace_id' \
  --arg trace_id "$app_trace_id"
echo "the ingress line of a request with no traceparent and no Cf-Connecting-Ip holds a new trace id and no address, and $app_deployment's line holds it too"

# --- 3. a missing and a malformed traceparent to the throwaway backend: the backend gets the ingress line's trace id with
# the flag 00, so the sampler of 0 sticks ------------------------------------------------------------------------------
# fresh_trace_through_ingress <label> [<curl argument>...]
fresh_trace_through_ingress() {
  local label="$1" marker="$1-$run" fresh_id
  shift
  send "$TUNNEL_NAMESPACE" "$backend_host" "$ingress_origin/cgi-bin/echo?marker=$marker" "$@"
  [ "$status" = 200 ] || fail "the backend answered $status through the ingress for the $label request"
  backend_traceparent "$marker"
  [[ $received =~ ^00-([0-9a-f]{32})-[0-9a-f]{16}-00$ ]] ||
    fail "the backend got no new traceparent with the flag 00 for the $label request"
  fresh_id="${BASH_REMATCH[1]}"
  wait_for_line traefik traefik "with the trace id the backend got for the $label request" \
    'has("DownstreamStatus") and .trace_id == $trace_id' --arg trace_id "$fresh_id"
  jq --exit-status --arg field "$address_field" 'has($field) | not' <<<"$line" >/dev/null ||
    fail "the line of the $label request holds an address that no header gave"
  echo "the $label request got a new trace id, which the backend got with the flag 00 and the ingress line holds, and no address"
}
fresh_trace_through_ingress missing
fresh_trace_through_ingress malformed --header "traceparent: malformed-$run"

# --- 4. the refused back-channel logout, a router Traefik answers itself --------------------------------------------------
refusal_marker="logout-$run"
since="$(date --utc +%Y-%m-%dT%H:%M:%S)"
send "$TUNNEL_NAMESPACE" "$UNROUTED_HOST" "$ingress_origin/auth/backchannel-logout?logout_token=$refusal_marker" --data x
wait_for_line traefik traefik "of the refused back-channel logout" \
  '.RouterName == ($router + "@file") and .StartUTC >= $since' --arg router "$refused_router" --arg since "$since"
assert_status_and_duration
assert_absent "$log" "$refusal_marker"
echo "the refused back-channel logout leaves one line with its router, the status $status and a duration, and no query"

# --- 5. a burst of sampled traceparents: the exporter's attempts on localhost:4318 stay out of the log ------------------
traefik_selector="$(kubectl --namespace traefik get deployment traefik -o json |
  yq '.spec.selector.matchLabels | to_entries | map(.key + "=" + .value) | join(",")')"
restarts() {
  kubectl --namespace traefik get pods --selector "$traefik_selector" \
    -o jsonpath='{range .items[*]}{.metadata.name}={.status.containerStatuses[0].restartCount} {end}'
}
warnings() {
  lines_where "$(kubectl --namespace traefik logs deployment/traefik)" \
    '.level == "warning" or .level == "warn" or .level == "error" or .level == "fatal" or .level == "panic"' | wc -l
}
restarts_before="$(restarts)"
warnings_before="$(warnings)"
burst_size=200
send "$TUNNEL_NAMESPACE" "$backend_host" "$ingress_origin/cgi-bin/echo?burst=[1-$burst_size]" \
  --header "traceparent: 00-$(openssl rand -hex 16)-$(openssl rand -hex 8)-01" --write-out '%{http_code}\n'
mapfile -t burst_statuses <<<"$status"
[ "${#burst_statuses[@]}" = "$burst_size" ] || fail "the burst got ${#burst_statuses[@]} answers, not $burst_size"
[ "$(printf '%s\n' "${burst_statuses[@]}" | sort -u)" = 200 ] || fail "a request of the burst did not get 200"
# The batch exporter tries every 5 seconds, so two rounds pass before the log is read; no event ends the wait.
sleep 12
kubectl --namespace traefik wait pod --selector "$traefik_selector" --for=condition=Ready --timeout=1m
[ "$(restarts)" = "$restarts_before" ] || fail "the ingress restarted during the burst of sampled traceparents"
[ "$(warnings)" = "$warnings_before" ] || fail "the ingress logged a warning or an error after the burst of sampled traceparents"
send "$TUNNEL_NAMESPACE" "$backend_host" "$ingress_origin/cgi-bin/echo?marker=after-burst-$run"
[ "$status" = 200 ] || fail "the ingress answered $status after the burst"
echo "after $burst_size requests with the sampled flag the ingress is Ready, has not restarted, writes no warning and still routes"

# --- 6. the LiteLLM front ---------------------------------------------------------------------------------------------
front_trace_id="$(openssl rand -hex 16)"
front_query_marker="front-query-$run"
front_header_marker="front-header-$run"
send "$FRONT_CALLER_NAMESPACE" litellm-front "$front_origin/v1/models?marker=$front_query_marker" \
  --header "traceparent: 00-$front_trace_id-$(openssl rand -hex 8)-00" --header "Cf-Connecting-Ip: $client_address" \
  --header "X-Probe: $front_header_marker"
wait_for_line "$LITELLM_NAMESPACE" litellm-front "with the sent trace id" 'has("DownstreamStatus") and .trace_id == $trace_id' \
  --arg trace_id "$front_trace_id"
assert_line_fields "$allowed_front_fields" /v1/models
assert_status_and_duration
assert_absent "$log" "$front_query_marker" "$front_header_marker" "$client_address"
echo "the front's line holds the sent trace id, a status and a duration, and no path, query or header"

# --- 7. every line of both pods' logs is JSON, access lines and general lines alike -----------------------------------
for deployment in "traefik traefik" "$LITELLM_NAMESPACE litellm-front"; do
  # shellcheck disable=SC2086 # the pair is the namespace and the deployment
  set -- $deployment
  log="$(kubectl --namespace "$1" logs "deployment/$2" --container "$(deployment_container "$1" "$2")")"
  [ -n "$log" ] || fail "the log of $2 is empty"
  not_json="$(jq --raw-input --raw-output 'select((try (fromjson | type) catch "text") != "object") | "x"' <<<"$log" |
    wc -l)"
  [ "$not_json" = 0 ] || fail "$not_json lines of the log of $2 are not JSON objects"
  echo "every line of the log of $2 is a JSON object"
done
