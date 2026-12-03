# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # the sourcing cell reads these variables; it sets APP_NAMESPACE and CLIENT_*.
# Sourced by the cells that drive the front and LiteLLM from client Pods with an app key: the caller sets
# LITELLM_NAMESPACE, APP_NAMESPACE, CLIENT_IMAGE and CLIENT_POD and sources tests/failure.sh. It waits for the layer, reads
# the model and the person budget from the ConfigMap the Deployment mounts, makes that budget and a key for the model that
# accepts a mocked answer through a port-forward with the master key, and defines the client Pod helpers and the request
# body; its exit trap removes what it made, and the sourcing cell sets idle_pod to a Pod it also wants removed.
namespace="$LITELLM_NAMESPACE"
for deployment in litellm litellm-front agent-egress; do
  kubectl --namespace "$namespace" rollout status "deployment/$deployment" --timeout=5m
done
service_port() { kubectl --namespace "$2" get service "$1" -o jsonpath='{.spec.ports[0].port}'; }
front_url="http://litellm-front.$namespace.svc.cluster.local:$(service_port litellm-front "$namespace")"
litellm_port="$(service_port litellm "$namespace")"
litellm_url="http://litellm.$namespace.svc.cluster.local:$litellm_port"
config_map="$(kubectl --namespace "$namespace" get deployment litellm \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')"
config="$(kubectl --namespace "$namespace" get configmap "$config_map" -o jsonpath='{.data.config\.yaml}')"
model="$(yq '.model_list[0].model_name' <<<"$config")"
budget="$(yq '.litellm_settings.max_end_user_budget_id' <<<"$config")"
# The job's dummy master key, through a port-forward, which no NetworkPolicy sees, as the operator reaches LiteLLM.
master_key="$(kubectl --namespace "$namespace" get secret litellm -o jsonpath='{.data.master_key}' | base64 --decode)"
echo "::add-mask::$master_key"
forward_log="$RUNNER_TEMP/litellm-port-forward.log"
kubectl --namespace "$namespace" port-forward service/litellm ":$litellm_port" > "$forward_log" 2>&1 &
forward=$!
app_key="" budget_made="" end_user=litellm-cells
# Removes on every exit what the cell made in LiteLLM, which the next cell on this cluster expects without budgets: the
# end user a request created, the key and the budget; best effort, as the cell's own result stands.
cleanup() {
  if [ -n "${local_port:-}" ] && [ -n "$budget_made" ]; then
    {
      admin /customer/delete "$(USER_ID="$end_user" yq --null-input --output-format json --indent 0 \
        '{"user_ids": [strenv(USER_ID)]}')"
      [ -z "$app_key" ] || admin /key/delete "$(KEY="$app_key" yq --null-input --output-format json --indent 0 \
        '{"keys": [strenv(KEY)]}')"
      admin /budget/delete "$(ID="$budget_made" yq --null-input --output-format json --indent 0 '{"id": strenv(ID)}')"
    } > /dev/null 2>&1 || true
  fi
  kubectl --namespace "$APP_NAMESPACE" delete pod "${idle_pod:-}" --ignore-not-found --wait=false \
    > /dev/null 2>&1 || true
  kill "$forward" 2>/dev/null || true
}
trap cleanup EXIT
for _ in $(seq 30); do grep -q '^Forwarding from 127.0.0.1:' "$forward_log" && break; sleep 1; done
local_port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$forward_log" | head -n 1)"
[ -n "$local_port" ] || fail "kubectl port-forward to the Service litellm did not start"
admin() {
  curl --silent --show-error --fail-with-body --max-time 30 --header "Authorization: Bearer $master_key" \
    --header 'Content-Type: application/json' --data "$2" "http://127.0.0.1:$local_port$1"
}
budget_made="$(admin /budget/new \
  "$(BUDGET="$budget" yq --null-input --output-format json '{"budget_id": strenv(BUDGET)}')" |
  yq --input-format json '.budget_id')"
[ "$budget_made" = "$budget" ] || fail "the master key made the budget $budget_made, not $budget"
# LiteLLM drops a request's mock_response unless the key's metadata, which only the master key sets, allows it.
key_made="$(admin /key/generate "$(MODEL="$model" yq --null-input --output-format json \
  '{"models": [strenv(MODEL)], "metadata": {"allow_client_mock_response": true}}')")"
app_key="$(yq --input-format json '.key' <<<"$key_made")"
[ -n "$app_key" ] && [ "$app_key" != null ] || fail "the master key made no key"
echo "::add-mask::$app_key"
# yq compares scalars, not arrays, with ==.
[ "$(MODEL="$model" yq --input-format json '(.models | length) == 1 and .models[0] == strenv(MODEL)' \
  <<<"$key_made")" = true ] ||
  fail "the master key made a key for $(yq --input-format json --output-format json --indent 0 '.models' \
    <<<"$key_made"), not [$model]"
echo "the master key made the person budget $budget and a key for $model"

client_pod_template="${CLIENT_POD//@IMAGE@/${CLIENT_IMAGE}}"
# kube-router refuses a new Pod's connection until its address joins the sets a policy admits, so every request retries
# a refused connection, as CLIENT_POD's own arguments do; a denial then holds past that delay too.
retry=(--retry 5 --retry-connrefused --retry-delay 2 --retry-max-time 30)
# start_client <namespace> <name> <labels as JSON> <argument>...: creates a client Pod with the labels that runs the
# image with the arguments (curl's, or a command); run_client waits for its end, deletes it and sets output to what it
# printed and exit_code to its exit.
start_client() {
  local namespace="$1" name="$2" labels="$3" client_pod
  shift 3
  client_pod="$(NAME="$name" LABELS="$labels" ARGUMENTS="$(printf '%s\n' "$@")" yq '
    .metadata.name = strenv(NAME) | .metadata.labels = (strenv(LABELS) | from_yaml) |
    .spec.containers[0].args = (strenv(ARGUMENTS) | split("\n"))' <<<"${client_pod_template//@NAME@/${name}}")"
  printf '%s\n' "$client_pod" | kubectl --namespace "$namespace" create -f - > /dev/null
}
# finish_client <namespace> <name> [<wait>]: waits for the Pod to end, 3m unless a wait such as 5m is given, and deletes
# it; sets output and exit_code as run_client.
finish_client() {
  local namespace="$1" name="$2" wait="${3:-3m}"
  kubectl --namespace "$namespace" wait "pod/$name" --timeout="$wait" \
    --for=jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}' > /dev/null ||
    fail "the client Pod $name in $namespace did not run to its end"
  exit_code="$(kubectl --namespace "$namespace" get "pod/$name" \
    -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}')"
  output="$(kubectl --namespace "$namespace" logs "pod/$name")"
  kubectl --namespace "$namespace" delete pod "$name" --wait --timeout=2m > /dev/null
}
run_client() {
  start_client "$@"
  finish_client "$1" "$2"
}
# call <namespace> <url> [<curl argument>...]: one request from a client Pod without labels; sets answer to the body
# and status to the HTTP status, 000 when no answer came.
call() {
  local namespace="$1" url="$2"
  shift 2
  run_client "$namespace" litellm-client '{}' --silent --max-time 90 "${retry[@]}" --write-out '\n%{http_code}' "$@" \
    "$url"
  status="${output##*$'\n'}"
  answer="${output%"$status"}"
}
authorized=(--header "Authorization: Bearer $app_key")
# post <url> <body> [<curl argument>...]: a JSON POST from the app namespace.
post() { call "$APP_NAMESPACE" "$1" --header 'Content-Type: application/json' --data "$2" "${@:3}"; }
# completion [<mock_response> [<prompt>]]: the body of a chat completion for the end user.
completion() {
  MODEL="$model" MOCK="${1-}" PROMPT="${2:-probe}" USER_ID="$end_user" yq --null-input --output-format json --indent 0 '
    {"model": strenv(MODEL), "messages": [{"role": "user", "content": strenv(PROMPT)}], "user": strenv(USER_ID)} +
    ((strenv(MOCK) | select(. != "") | {"mock_response": .}) // {})'
}

