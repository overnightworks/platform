#!/usr/bin/env bash
# Spec: PD-4, PD-5, PD-6.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
# shellcheck source=gateway_session.sh
source "$(dirname "${BASH_SOURCE[0]}")/gateway_session.sh"
# gateway_session.sh's exit trap, after the Pod private-listener of the reach probes below.
trap 'kubectl --namespace "$namespace" delete pod private-listener --ignore-not-found --wait=false >/dev/null 2>&1 || true
  cleanup' EXIT
egress_address="$(kubectl --namespace "$namespace" get service agent-egress -o jsonpath='{.spec.clusterIP}')"
egress_port="$(port_of_service agent-egress "$namespace")"
host_aliases="$(kubectl --namespace "$namespace" get deployment litellm -o json | yq '.spec.template.spec.hostAliases')"
[ "$(yq '.[0].ip' <<<"$host_aliases")" = "$egress_address" ] ||
  fail "LiteLLM's hostAliases do not name agent-egress's address $egress_address"
provider_host="$(yq '.[0].hostnames[0]' <<<"$host_aliases")"
deployment_config_map() {
  kubectl --namespace "$namespace" get deployment "$1" \
    -o jsonpath="{.spec.template.spec.volumes[?(@.name==\"$2\")].configMap.name}"
}
allowed_config="$(kubectl --namespace "$namespace" get configmap "$(deployment_config_map agent-egress allowed)" \
  -o jsonpath='{.data.allowed\.yml}')"
allowed_hosts="$(yq '[.tcp.routers[].rule | capture("^HostSNI[(]`(?P<host>[^`]+)`[)]$").host] | sort | .[]' \
  <<<"$allowed_config")"
alias_hosts="$(yq '.[0].hostnames | sort | .[]' <<<"$host_aliases")"
[ "$alias_hosts" = "$allowed_hosts" ] ||
  fail "LiteLLM's hostAliases name [${alias_hosts//$'\n'/ }], agent-egress's routers allow [${allowed_hosts//$'\n'/ }]"
echo "LiteLLM's hostAliases name exactly the SNIs agent-egress allows: ${alias_hosts//$'\n'/ }"
# Both Traefiks of the layer run the image of the cluster's ingress, whose owner is infrastructure/traefik/values.yaml.
traefik_image="$(yq '.image.registry + "/" + .image.repository + ":" + .versionOverride + "@" + .image.digest' \
  infrastructure/traefik/values.yaml)"
for deployment in litellm-front agent-egress; do
  image="$(kubectl --namespace "$namespace" get deployment "$deployment" \
    -o jsonpath='{.spec.template.spec.containers[0].image}')"
  [ "$image" = "$traefik_image" ] ||
    fail "$deployment runs $image, not $traefik_image of infrastructure/traefik/values.yaml"
done
echo "litellm-front and agent-egress run $traefik_image, the image of infrastructure/traefik/values.yaml"

# C0: the front closes an idle kept-alive connection at the idleTimeout of its static configuration. The probe Pod
# starts here and is read at the end of the cell, whose other cells take longer than the timeout, so the wait costs no
# time of its own. Two connections to the front's own 404 (which no LiteLLM answer resembles) idle in parallel: one is
# used again 15 s below the timeout, the other 10 s past it.
idle_timeout="$(yq '.entryPoints.api.transport.respondingTimeouts.idleTimeout' \
  infrastructure/litellm/front-traefik.yml)"
[[ $idle_timeout =~ ^[1-9][0-9]*s$ ]] || fail "front-traefik.yml's idleTimeout is $idle_timeout, not whole seconds"
idle_seconds="${idle_timeout%s}"
idle_probe="$(cat <<'EOF'
host="$1" port="$2" idle="$3"
request() { printf 'GET /v1/chat/completions HTTP/1.1\r\nHost: %s\r\n\r\n' "$host"; }
# The first request retries until the front admits this Pod's address.
for _ in $(seq 15); do
  request | timeout 5 nc "$host" "$port" | grep -q '^HTTP/1.1 404' && break
  sleep 2
done
# Each connection asks again after its sleep and the Pod counts answers; the subshell feeding nc sleeps instead of
# ending, so nc's stdin stays open, and nc's own messages ("punt!" when the front closes) go to a file, not the log.
{ request; sleep $((idle - 15)); request; sleep 3; } |
  timeout $((idle - 15 + 10)) nc "$host" "$port" > reused.out 2> reused.err &
{ request; sleep $((idle + 10)); request; sleep 3; } |
  timeout $((idle + 10 + 10)) nc "$host" "$port" > held.out 2> held.err
wait
echo "reused $(grep -c '^HTTP/1.1 404' reused.out) held $(grep -c '^HTTP/1.1 404' held.out)"
EOF
)"
idle_pod=front-idle-probe
start_client "$APP_NAMESPACE" "$idle_pod" '{}' sh -c \
  'cd "$(mktemp -d)"; driver="$(printf %s "$1" | base64 -d)"; shift; eval "$driver"' sh \
  "$(base64 --wrap=0 <<<"$idle_probe")" "litellm-front.$namespace.svc.cluster.local" \
  "$(port_of_service litellm-front "$namespace")" "$idle_seconds"

# C1: the front passes its four routes to LiteLLM, whose key check answers a call without a key, and nothing else.
post "$front_url/v1/chat/completions" '{}'
chat_status="$status"
post "$front_url/v1/images/generations" '{}'
pictures_status="$status"
call "$APP_NAMESPACE" "$front_url/v1/models"
models_status="$status"
call "$APP_NAMESPACE" "$front_url/v1/model/info"
[ "$chat_status $pictures_status $models_status $status" = "401 401 401 401" ] ||
  fail "the four routes without a key got $chat_status $pictures_status $models_status $status through the front, \
not LiteLLM's 401"
echo "POST /v1/chat/completions, POST /v1/images/generations, GET /v1/models and GET /v1/model/info without a key get" \
  "LiteLLM's 401"
# front_refused <request>: the last call got the front's own 404, Go's text, which none of LiteLLM's answers is; a
# wrong method on one of the four paths would get LiteLLM's 401 or 405 if the front passed it.
front_refused() {
  [ "$status" = 404 ] && grep -qx '404 page not found' <<<"$answer" ||
    fail "$1 through the front got $status, not the front's 404"
}
call "$APP_NAMESPACE" "$front_url/v1/chat/completions"
front_refused "GET /v1/chat/completions"
call "$APP_NAMESPACE" "$front_url/v1/images/generations"
front_refused "GET /v1/images/generations"
call "$APP_NAMESPACE" "$front_url/model/info" "${authorized[@]}"
front_refused "GET /model/info with the key"
post "$front_url/v1/models" '{}'
front_refused "POST /v1/models"
post "$front_url/key/generate" '{}' --header "Authorization: Bearer $master_key"
front_refused "POST /key/generate with the master key"
echo "GET on the two POST routes, GET /model/info, POST /v1/models and POST /key/generate with the master key \
get the front's 404"
# The app key reads its own model's window and prices, without a credential.
call "$APP_NAMESPACE" "$front_url/v1/model/info" "${authorized[@]}"
model_info="$answer"
[ "$status" = 200 ] || fail "GET /v1/model/info with the key through the front got $status, not 200"
[ "$(MODEL="$model" yq --input-format json '
  (.data | length) == 1 and .data[0].model_name == strenv(MODEL) and
  (.data | all_c(.model_info | (has("max_input_tokens") and has("input_cost_per_token") and
    has("output_cost_per_token") and has("cache_read_input_token_cost") and
    has("cache_creation_input_token_cost"))))' <<<"$model_info")" = true ] && ! grep -q '"api_key"' <<<"$model_info" ||
  fail "GET /v1/model/info with the key lists other models, lacks a window or price, or shows an api_key"
echo "GET /v1/model/info with the key lists its model with window and the four prices and no api_key"
# A query string gets query-refused's 400 on both of query-caught's redirects, 302 for a GET and 307 for a POST; each
# request is one LiteLLM would answer with 200.
mock="mocked-$(openssl rand -hex 8)"
call "$APP_NAMESPACE" "$front_url/v1/models?model=$model" "${authorized[@]}"
[ "$status" = 400 ] || fail "GET /v1/models with a query string through the front got $status, not 400"
post "$front_url/v1/chat/completions?model=$model" "$(completion "$mock")" "${authorized[@]}"
[ "$status" = 400 ] || fail "POST /v1/chat/completions with a query string through the front got $status, not 400"
call "$APP_NAMESPACE" "$front_url/v1/model/info?litellm_model_id=$(yq --input-format json '.data[0].model_info.id' \
  <<<"$model_info")" "${authorized[@]}"
[ "$status" = 400 ] || fail "GET /v1/model/info with a query string through the front got $status, not 400"
echo "a query string gets 400 through the front on a GET and on a POST"
post "$front_url/v1/chat/completions" "$(completion "$mock")" "${authorized[@]}"
[ "$status" = 200 ] && [ "$(yq --input-format json '.choices[0].message.content' <<<"$answer")" = "$mock" ] ||
  fail "a mocked completion with the key through the front got $status without the mocked answer: $(yq \
    --input-format json '.error.message // .detail // "no error message"' <<<"$answer" 2>/dev/null | head -c 600)"
echo "a completion with the key made by the master key gets the mock_response answer through the front"

# C2: outside the three app namespaces no pod reaches the front, and only the front reaches LiteLLM.
# expect_denied <source namespace> <url>: a client Pod without labels in the namespace gets no answer from the URL but
# one from the API server, so neither a broken Pod nor its DNS passes as the denial.
control_url="http://kubernetes.default.svc.cluster.local:$(port_of_service kubernetes default)/"
expect_denied() {
  run_client "$1" litellm-client '{}' --silent --connect-timeout 5 --max-time 10 "${retry[@]}" \
    --write-out '%{http_code}\n' --output /dev/null "$2" --output /dev/null "$control_url"
  [[ $output =~ ^000$'\n'[1-5][0-9][0-9]$ ]] ||
    fail "a pod in $1 got [${output//$'\n'/ }] from $2 and the API server, not 000 and an answer"
}
kubectl create namespace "$OTHER_NAMESPACE"
for source in "$OTHER_NAMESPACE" "$namespace"; do expect_denied "$source" "$front_url/v1/models"; done
for source in "$APP_NAMESPACE" "$namespace"; do expect_denied "$source" "$litellm_url/health/liveliness"; done
kubectl delete namespace "$OTHER_NAMESPACE" --wait --timeout=2m
echo "pods in $OTHER_NAMESPACE and $namespace get no answer from the front, in $APP_NAMESPACE and $namespace none from" \
  "LiteLLM, and each an answer from the API server"
# The job's provider keys are dummies: the provider refuses the key, and LiteLLM reports that refusal as the 401 it
# received, with the provider's own error type, where a failed dial would end in a 5xx connection error. Nothing paid
# is called.
post "$front_url/v1/chat/completions" "$(completion)" "${authorized[@]}"
[ "$status" = 401 ] && grep -q authentication_error <<<"$answer" ||
  fail "a completion with the dummy provider key through the front got $status, not the provider's refusal: $(yq \
    --input-format json '.error.message // .detail // "no error message"' <<<"$answer" 2>/dev/null | head -c 600)"
echo "a completion with the dummy provider key through the front ends in the provider's refusal, LiteLLM's $status"

# A Pod with the labels of a workload's Pod template in LiteLLM's namespace meets that workload's policies; it also
# matches the workload's Service while it runs, so no request to that Service runs beside it. The providers come last,
# one target each.
private_listener "$namespace"
mapfile -t provider_targets < <(sed 's/$/:443/' <<<"$alias_hosts")
targets=("postgres.$namespace.svc.cluster.local:$(port_of_service postgres "$namespace")" "$egress_address:$egress_port"
  "kubernetes.default.svc.cluster.local:$(port_of_service kubernetes default)" "$listener_target" "${provider_targets[@]}")
# One line, as run_client passes each argument as a line. A target is closed only when curl tried an address and
# connected to none, so a name DNS does not resolve under the policy is unresolved, not closed.
reach_script='for target; do result="$(curl --verbose --silent --output /dev/null --write-out "connects=%{num_connects}" --connect-timeout 5 --max-time 8 --retry 5 --retry-connrefused --retry-delay 2 --retry-max-time 12 "http://$target/" 2>&1)"; case "$result" in *connects=1*) echo "$target open" ;; *"Trying "*) echo "$target closed" ;; *) echo "$target unresolved" ;; esac; done'
# expect_reach <labels as JSON> <open|closed per target>...: the last verdict holds for every target after it too.
expect_reach() {
  local labels="$1" expected="" index verdicts
  shift
  verdicts=("$@")
  run_client "$namespace" litellm-reach "$labels" sh -c "$reach_script" sh "${targets[@]}"
  printf '%s\n' "$output"
  for index in "${!targets[@]}"; do expected+="${targets[$index]} ${verdicts[index]:-${verdicts[-1]}}"$'\n'; done
  [ "$output" = "${expected%$'\n'}" ] || fail "a Pod with the labels $labels does not reach exactly as its policy says"
}
template_labels() { kubectl --namespace "$namespace" get deployment "$1" -o jsonpath='{.spec.template.metadata.labels}'; }
expect_reach "$(template_labels litellm)" open open closed closed closed
expect_reach "$(template_labels agent-egress)" closed closed closed closed open
expect_reach "$(template_labels litellm-front)" closed closed closed closed closed
expect_reach '{}' open closed open open open
echo "LiteLLM reaches only its Postgres and agent-egress, agent-egress only the providers' 443, the front no target," \
  "though DNS resolves for both, none of the three the listener at $listener_target, a Pod without labels all but" \
  "agent-egress"
# The listener covers the private range the Pods sit in; the policies themselves hold the rest of the ranges.
internet_rules_exclude_the_refused_ranges "$namespace"
# PD-6: agent-egress sends only where the egress policies that hold its Pod allow: its own, to cluster DNS alone, and
# public-https.
live="$(kubectl --namespace "$namespace" get deployment,networkpolicy -o yaml | yq '.items[] | split_doc')"
policies="$(egress_policies_of agent-egress <<<"$live")"
[ "$policies" = $'agent-egress\npublic-https' ] ||
  fail "the egress policies of agent-egress's Pod are '${policies//$'\n'/ }', not exactly its own and public-https"
destinations="$(destinations_of agent-egress <<<"$live")"
[ "$destinations" = '[["kube-system/kube-dns"]]' ] ||
  fail "agent-egress's own policy reaches '$destinations', not cluster DNS alone"
echo "agent-egress sends only to cluster DNS, by its own policy, and through public-https"

# A handshake whose SNI no router allows ends in the gateway, which dials nothing. The provider's SNI passes to the
# provider, whose certificate completes the handshake: curl verifies it against its CA bundle for that name and ends 0
# with a verify result of 0. The request that follows carries no key and calls nothing paid. curl waits past Traefik's
# 30 s dial timeout, so a dropped dial ends in the gateway too. Exit 35 is curl's failed handshake: a refused connection
# to the gateway (7), a certificate (60) or a timeout (28) fail the cell, and so does a dial error.
# sni_handshake <SNI>: a Pod with LiteLLM's labels opens TLS with the SNI to agent-egress; sets exit_code, output to
# curl's errors and, when it connected, its verify result as the last line (a refused attempt that a retry followed
# stays above it), and dial_error to the dial errors the gateway logged since.
sni_handshake() {
  local start
  start="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  run_client "$namespace" litellm-sni '{"app.kubernetes.io/name": "litellm"}' --silent --show-error --output /dev/null \
    --max-time 45 "${retry[@]}" --write-out '%{ssl_verify_result}' --resolve "$1:$egress_port:$egress_address" \
    "https://$1:$egress_port/"
  local gateway_log
  gateway_log="$(kubectl --namespace "$namespace" logs deployment/agent-egress --since-time="$start")" ||
    fail "the log of agent-egress cannot be read after the SNI $1"
  dial_error="$(grep 'Error while dialing backend' <<<"$gateway_log" || true)"
}
sni_handshake "$THIRD_SNI"
[ "$exit_code" = 35 ] && [ -z "$dial_error" ] ||
  fail "the SNI $THIRD_SNI did not end in the gateway without a dial: exit $exit_code, $output, [$dial_error]"
echo "agent-egress ends the SNI $THIRD_SNI without a dial: $output"
sni_handshake "$provider_host"
[ "$exit_code" = 0 ] && [ "${output##*$'\n'}" = 0 ] && [ -z "$dial_error" ] ||
  fail "the SNI $provider_host did not complete a verified TLS handshake with the provider: exit $exit_code, $output,
[$dial_error]"
echo "agent-egress passes $provider_host to the provider, whose certificate completes the handshake"

# LiteLLM's start check, read from the live Deployment, runs in a client Pod under the same busybox sh with fake
# values: every key or password that is empty, ends in a newline or holds a space or a non-ASCII byte, and a password
# outside A-Z a-z 0-9 - _, ends the start naming only its variable; a good set reaches the exec with no core dump
# allowed, which a stand-in litellm on the PATH reports. The Pod's hard core limit must allow a dump, or that 0 would
# prove nothing about the start's own. The Pod prints names and exit codes, never a value.
start_command="$(kubectl --namespace "$namespace" get deployment litellm -o json |
  yq --output-format json --indent 0 '.spec.template.spec.containers[] | select(.name == "litellm") | .command')"
[ "$(yq '.[0:2] | join(" ")' <<<"$start_command")" = "/bin/sh -c" ] ||
  fail "LiteLLM's command is $start_command, not /bin/sh -c and its start"
start_check_driver="$(cat <<'EOF'
start="$(printf %s "$1" | base64 -d)"
good=fake-value_0
newline='
'
non_ascii="$(printf 'fake\303\251')"
stand_in="$(mktemp -d)"
printf '#!/bin/sh\necho "reached the exec with core limit $(ulimit -c)"\n' > "$stand_in/litellm"
chmod +x "$stand_in/litellm"
# The start inherits the highest core limit the Pod may set, so only its own limit makes the stand-in report 0.
ulimit -S -c "$(ulimit -H -c)"
# attempt_start <case> <variable> <value>: the start with every variable good but the one named; prints the case, the
# variable, the start's exit and whether its error begins by naming that variable.
attempt_start() {
  errors="$(env ANTHROPIC_API_KEY="$good" OPENAI_API_KEY="$good" LITELLM_MASTER_KEY="$good" \
    UI_USERNAME="$good" UI_PASSWORD="$good" DATABASE_PASSWORD="$good" "$2=$3" PATH="$stand_in:$PATH" sh -c "$start" 2>&1 > /dev/null)"
  code=$?
  case "$errors" in "litellm: $2 "*) named=named ;; *) named=unnamed ;; esac
  echo "$1 $2 $code $named"
}
for variable in ANTHROPIC_API_KEY OPENAI_API_KEY LITELLM_MASTER_KEY UI_USERNAME UI_PASSWORD DATABASE_PASSWORD; do
  attempt_start empty "$variable" ""
  attempt_start newline "$variable" "$good$newline"
  attempt_start space "$variable" "fake value"
  attempt_start non-ascii "$variable" "$non_ascii"
done
attempt_start url-unsafe DATABASE_PASSWORD "fake/value"
[ "$(ulimit -H -c)" != 0 ] && echo "the Pod may dump cores" || echo "the Pod may dump no core"
echo "good $(env ANTHROPIC_API_KEY="$good" OPENAI_API_KEY="$good" LITELLM_MASTER_KEY="$good" \
  UI_USERNAME="$good" UI_PASSWORD="$good" DATABASE_PASSWORD="$good" PATH="$stand_in:$PATH" sh -c "$start" 2> /dev/null)"
EOF
)"
run_client "$namespace" litellm-start '{}' sh -c 'driver="$(printf %s "$1" | base64 -d)"; shift; eval "$driver"' sh \
  "$(base64 --wrap=0 <<<"$start_check_driver")" "$(yq '.[2]' <<<"$start_command" | base64 --wrap=0)"
expected=""
for variable in ANTHROPIC_API_KEY OPENAI_API_KEY LITELLM_MASTER_KEY UI_USERNAME UI_PASSWORD DATABASE_PASSWORD; do
  for case_name in empty newline space non-ascii; do expected+="$case_name $variable 1 named"$'\n'; done
done
expected+="url-unsafe DATABASE_PASSWORD 1 named"$'\n'"the Pod may dump cores"$'\n'
expected+="good reached the exec with core limit 0"
[ "$exit_code" = 0 ] && [ "$output" = "$expected" ] || fail "LiteLLM's start check answered, exit $exit_code:
$output"
echo "LiteLLM's start refuses each bad key and password naming only its variable, and a good set reaches the exec" \
  "with core limit 0"

# C0's result: the connection used again 15 s below the timeout still answered, and the one used 10 s past it did not.
finish_client "$APP_NAMESPACE" "$idle_pod" "$((idle_seconds + 60))s"
[ "$exit_code" = 0 ] || fail "the idle probe Pod ended with $exit_code: $output"
counts="$(grep -E '^reused [0-9]+ held [0-9]+$' <<<"$output" | tail -n 1 || true)"
[ -n "$counts" ] || fail "the idle probe printed no counts of answers: $output"
read -r _ reused _ held <<<"$counts"
[ "$reused $held" = "2 1" ] ||
  fail "two connections idle $((idle_seconds - 15)) s and $((idle_seconds + 10)) s against the idleTimeout $idle_timeout were answered $reused and $held times in all, not 2 and 1"
echo "an idle connection to the front answers again $((idle_seconds - 15)) s into its idleTimeout $idle_timeout and is" \
  "closed by the front $((idle_seconds + 10)) s in"
