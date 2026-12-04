#!/usr/bin/env bash
# In k3d: LiteLLM's own admin page works in the pod as it runs, with the read-only root and the 64Mi /tmp, through
# `kubectl port-forward`, the one way anything reaches it: /ui serves its page and an asset of it, the sign-in route the
# page calls (POST /v2/login) refuses a wrong password and, with the UI_USERNAME and UI_PASSWORD of a Secret this cell
# makes with random values, hands out a session; with that session's key alone, the routes the page calls change a budget
# row's amount (/budget/update) and an app key's max_budget (/key/update); the key keeps enable_prompt_caching in its
# metadata, its models and its routes, and `mise run litellm:keys --plan` still lists both amounts as changes. The
# session's expiry, which the key and its token carry, is printed.
# The Kustomization litellm is suspended meanwhile, so that it restores neither the table nor the Deployment's
# environment, which the cell changes by the two variables, and resumed on every exit after both are restored.
# Proves the unproven of platform#903: the page loads and signs in under the pod's read-only root and keeps a key's fields.
set -euo pipefail
# No value of this cell reaches a trace.
{ set +x; } 2>/dev/null
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# The tasks fall back to the PC's kubeconfig, so the job's cluster is named for them.
export KUBECONFIG="$HOME/.kube/config"
namespace="$LITELLM_NAMESPACE"
app_alias=presentator
ui_secret=litellm-ui-cell
forward="" local_port="" master_key="" session_key="" app_key="" env_original="" table_original="" budget_made=""
# api <bearer> <path> [<JSON body>]: a call to LiteLLM through the port-forward, which prints the reply; the bearer goes
# through curl's stdin.
api() {
  local body=()
  [ -z "${3-}" ] || body=(--data "$3")
  printf 'header = "Authorization: Bearer %s"\n' "$1" |
    curl --silent --show-error --fail-with-body --max-time 30 --config - \
      --header 'Content-Type: application/json' "${body[@]}" "http://127.0.0.1:$local_port$2"
}
admin() { api "$master_key" "$@"; }
# attempt <command>...: a cleanup step; one that fails is named and fails the cell after the rest ran.
attempt() {
  "$@" || {
    echo "::error::the cleanup step '$1 ${2-}' failed"
    deletion_failures=$((deletion_failures + 1))
  }
}
set_table() {
  kubectl --namespace "$namespace" patch configmap litellm-keys --type merge \
    --patch "$(TABLE="$1" yq --null-input --output-format json --indent 0 '{"data": {"keys.yaml": strenv(TABLE)}}')" >/dev/null
}
# set_env <JSON list>: the litellm container's environment, replaced whole, and the rollout it causes.
set_env() {
  kubectl --namespace "$namespace" patch deployment litellm --type json \
    --patch "$(ENV="$1" yq --null-input --output-format json --indent 0 \
      '[{"op": "replace", "path": "/spec/template/spec/containers/0/env", "value": (strenv(ENV) | from_json)}]')" >/dev/null
  kubectl --namespace "$namespace" rollout status deployment/litellm --timeout=5m
}
discard() { "$@" >/dev/null; }
# Removes what the cell made on every exit: the key, the session's key and the budget, then the port-forward the
# deletions need, the environment, the Secret and the table, and last resumes the Kustomization, which restores what Flux
# owns.
cleanup() {
  local cell_status=$?
  if [ -n "$local_port" ]; then
    [ -z "$app_key" ] || attempt discard admin /key/delete "$(KEY="$app_key" yq --null-input --output-format json --indent 0 '{"keys": [strenv(KEY)]}')"
    [ -z "$session_key" ] || attempt discard admin /key/delete "$(KEY="$session_key" yq --null-input --output-format json --indent 0 '{"keys": [strenv(KEY)]}')"
    [ -z "$budget_made" ] || attempt discard admin /budget/delete "$(ID="$budget_made" yq --null-input --output-format json --indent 0 '{"id": strenv(ID)}')"
  fi
  [ -z "$forward" ] || kill "$forward" 2>/dev/null || true
  [ -z "$env_original" ] || attempt set_env "$env_original"
  delete_object --namespace "$namespace" delete secret "$ui_secret" --ignore-not-found
  [ -z "$table_original" ] || attempt set_table "$table_original"
  attempt flux resume kustomization litellm
  end_deletions "$cell_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
kubectl --namespace "$KEYCLOAK_NAMESPACE" wait job/config-cli --for=condition=Complete --timeout=5m
kubectl --namespace "$namespace" rollout status deployment/litellm --timeout=5m

# equal_numbers <a> <b>: whether two numbers are equal as numbers, however each is written.
equal_numbers() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a != "" && b != "" && a + 0 == b + 0) }'; }
# jwt_claim <token> <field>: a claim of the session token's payload; the signature is LiteLLM's to check.
jwt_claim() {
  local payload
  payload="$(cut -d. -f2 <<<"$1" | tr '_-' '/+')"
  while [ $((${#payload} % 4)) -ne 0 ]; do payload+="="; done
  base64 --decode <<<"$payload" | yq --input-format json ".$2"
}

config_map="$(kubectl --namespace "$namespace" get deployment litellm \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')"
budget_id="$(kubectl --namespace "$namespace" get configmap "$config_map" -o jsonpath='{.data.config\.yaml}' |
  yq '.litellm_settings.max_end_user_budget_id')"
table_original="$(kubectl --namespace "$namespace" get configmap litellm-keys -o jsonpath='{.data.keys\.yaml}')"
period="$(yq '.period' <<<"$table_original")"
parallel="$(yq ".apps.$app_alias.parallel" <<<"$table_original")"
front_routes_map="$(kubectl --namespace "$namespace" get deployment litellm-front \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="routes")].configMap.name}')"
expected_routes="$(kubectl --namespace "$namespace" get configmap "$front_routes_map" -o jsonpath='{.data.route\.yml}' |
  grep -o 'Path([`][^`]*[`])' | sed 's/^Path([`]//; s/[`])$//' | sort | paste -sd,)"
[ -n "$expected_routes" ] || fail "the front's rules name no route"

flux suspend kustomization litellm
# The table keeps one row, whose key the cell makes, so that --plan names no missing key.
set_table "$(ALIAS="$app_alias" yq '.apps |= with_entries(select(.key == strenv(ALIAS)))' <<<"$table_original")"

# The pod gets the two variables from a Secret of random values; the Deployment's other variables stay.
ui_username="ui-$(openssl rand -hex 4)"
ui_password="$(openssl rand -hex 16)"
echo "::add-mask::$ui_password"
printf '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"%s"},"data":{"username":"%s","password":"%s"}}' "$ui_secret" \
  "$(printf '%s' "$ui_username" | base64 --wrap=0)" "$(printf '%s' "$ui_password" | base64 --wrap=0)" |
  kubectl --namespace "$namespace" create -f - >/dev/null
env_original="$(kubectl --namespace "$namespace" get deployment litellm -o json |
  yq --input-format json --output-format json --indent 0 '.spec.template.spec.containers[0].env')"
set_env "$(SECRET="$ui_secret" yq --input-format json --output-format json --indent 0 '
  map(select(.name != "UI_USERNAME" and .name != "UI_PASSWORD")) +
  [{"name": "UI_USERNAME", "valueFrom": {"secretKeyRef": {"name": strenv(SECRET), "key": "username"}}},
   {"name": "UI_PASSWORD", "valueFrom": {"secretKeyRef": {"name": strenv(SECRET), "key": "password"}}}]' <<<"$env_original")"

master_key="$(kubectl --namespace "$namespace" get secret litellm -o jsonpath='{.data.master_key}' | base64 --decode)"
echo "::add-mask::$master_key"
litellm_port="$(kubectl --namespace "$namespace" get service litellm -o jsonpath='{.spec.ports[0].port}')"
forward_log="$RUNNER_TEMP/litellm-page-port-forward.log"
kubectl --namespace "$namespace" port-forward service/litellm ":$litellm_port" >"$forward_log" 2>&1 &
forward=$!
for _ in $(seq 30); do grep -q '^Forwarding from 127.0.0.1:' "$forward_log" && break; sleep 1; done
local_port="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$forward_log" | head -n 1)"
[ -n "$local_port" ] || fail "kubectl port-forward to the Service litellm did not start"
for _ in $(seq 60); do admin /budget/list >/dev/null 2>&1 && break; sleep 2; done
[ "$(admin /budget/list | yq --input-format json 'length')" = 0 ] || fail "the cell expects a LiteLLM without budgets"
[ "$(admin '/key/list?return_full_object=true&size=100' | yq --input-format json '[.keys[] | select(.key_alias == "'"$app_alias"'")] | length')" = 0 ] ||
  fail "the cell expects a LiteLLM without a key $app_alias"

# The page and its sign-in under the read-only root.
page="$(curl --silent --location --max-time 30 --write-out '\n%{http_code}' "http://127.0.0.1:$local_port/ui/")"
[ "${page##*$'\n'}" = 200 ] && grep -qi '<html' <<<"$page" || fail "/ui did not serve its page: status ${page##*$'\n'}"
asset="$(grep -o '"[^"]*_next/static/[^"]*\.js"' <<<"$page" | head -n 1 | tr -d '"')"
[[ $asset == /* ]] || fail "the page names no script asset"
asset_status="$(curl --silent --output /dev/null --max-time 30 --write-out '%{http_code}' "http://127.0.0.1:$local_port$asset")"
[ "$asset_status" = 200 ] || fail "the page's script $asset answered $asset_status, not 200"
echo "/ui serves its page and its script through the port-forward"
sign_in_body() { USER_NAME="$1" PASSWORD="$2" yq --null-input --output-format json --indent 0 '{"username": strenv(USER_NAME), "password": strenv(PASSWORD)}'; }
sign_in() {
  curl --silent --max-time 30 --write-out '\n%{http_code}' --header 'Content-Type: application/json' \
    --data "$(sign_in_body "$1" "$2")" "http://127.0.0.1:$local_port/v2/login"
}
refused="$(sign_in "$ui_username" "$(openssl rand -hex 16)")"
[ "${refused##*$'\n'}" = 401 ] || fail "a wrong password was answered ${refused##*$'\n'}, not 401"
signed_in="$(sign_in "$ui_username" "$ui_password")"
[ "${signed_in##*$'\n'}" = 200 ] || fail "the sign-in with UI_USERNAME and UI_PASSWORD was answered ${signed_in##*$'\n'}, not 200"
token="$(yq --input-format json '.token' <<<"${signed_in%$'\n'*}")"
echo "::add-mask::$token"
session_key="$(jwt_claim "$token" key)"
[ -n "$session_key" ] && [ "$session_key" != null ] || fail "the session token holds no key"
echo "::add-mask::$session_key"
session_expires="$(admin "/key/info?key=$session_key" | yq --input-format json '.info.expires')"
echo "the page's session key expires at $session_expires; its token at $(date --utc --date "@$(jwt_claim "$token" exp)" +%FT%TZ)"
echo "a wrong password is refused with 401 and the Secret's username and password sign in"

# The rows the page edits: the person budget, and an app key with the fields the table makes it carry.
expected_models="$(admin /v1/models | yq --input-format json '[.data[].id] | sort | join(",")')"
[ -n "$expected_models" ] || fail "LiteLLM lists no model"
budget_made="$(admin /budget/new "$(ID="$budget_id" PERIOD="$period" yq --null-input --output-format json --indent 0 \
  '{"budget_id": strenv(ID), "max_budget": 99, "budget_duration": strenv(PERIOD)}')" | yq --input-format json '.budget_id')"
app_key="$(admin /key/generate "$(ALIAS="$app_alias" PERIOD="$period" PARALLEL="$parallel" MODELS="$expected_models" \
  ROUTES="$expected_routes" yq --null-input --output-format json --indent 0 '
  {"key_alias": strenv(ALIAS), "max_budget": 7, "budget_duration": strenv(PERIOD),
  "max_parallel_requests": (strenv(PARALLEL) | to_number), "models": (strenv(MODELS) | split(",")),
  "allowed_routes": (strenv(ROUTES) | split(",")), "metadata": {"enable_prompt_caching": true}}')" | yq --input-format json '.key')"
echo "::add-mask::$app_key"
key_field() { admin "/key/info?key=$app_key" | yq --input-format json ".info.$1"; }
key_list() { admin "/key/info?key=$app_key" | yq --input-format json ".info.$1 | sort | join(\",\")"; }

# The routes the page calls, with the session's key alone.
new_budget=77 new_key_budget=8
api "$session_key" /budget/update "$(ID="$budget_id" AMOUNT="$new_budget" yq --null-input --output-format json --indent 0 \
  '{"budget_id": strenv(ID), "max_budget": (strenv(AMOUNT) | to_number)}')" >/dev/null
api "$session_key" /key/update "$(KEY="$app_key" AMOUNT="$new_key_budget" yq --null-input --output-format json --indent 0 \
  '{"key": strenv(KEY), "max_budget": (strenv(AMOUNT) | to_number)}')" >/dev/null
equal_numbers "$(admin /budget/list | yq --input-format json ".[] | select(.budget_id == \"$budget_id\") | .max_budget")" "$new_budget" ||
  fail "the page's route did not set the budget row's amount to $new_budget"
equal_numbers "$(key_field max_budget)" "$new_key_budget" || fail "the page's route did not set the key's max_budget to $new_key_budget"
echo "the session's key set the budget row's amount to $new_budget and the app key's max_budget to $new_key_budget"
[ "$(key_field metadata.enable_prompt_caching)" = true ] || fail "the key lost enable_prompt_caching"
[ "$(key_list models)" = "$expected_models" ] && [ "$(key_list allowed_routes)" = "$expected_routes" ] ||
  fail "the key's models or routes changed: $(key_list models) $(key_list allowed_routes)"
[ "$(key_field budget_duration)" = "$period" ] && equal_numbers "$(key_field max_parallel_requests)" "$parallel" ||
  fail "the key's period or parallel limit changed"
echo "the key keeps enable_prompt_caching, its models, its routes, its period and its parallel limit"

plan="$(mise run litellm:keys --plan 2>&1)" && plan_status=0 || plan_status=$?
[ "$plan_status" = 2 ] || fail "litellm:keys --plan ended $plan_status, not 2: $plan"
grep -q "budget $budget_id max_budget $new_budget -> " <<<"$plan" && grep -q "key $app_alias max_budget $new_key_budget -> " <<<"$plan" ||
  fail "--plan did not list both amounts as changes: $plan"
echo "litellm:keys --plan still lists both amounts as changes and exits 2"
