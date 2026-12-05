#!/usr/bin/env bash
# Spec: OPS-42, PD-16.
# In k3d: LiteLLM's own admin page works in the pod as it runs, with the read-only root and the 64Mi /tmp, through
# `kubectl port-forward`, the one way anything reaches it, which the task `litellm:ui` (scripts/litellm_ui.sh, driven here
# with a stand-in clipboard and browser) starts: the address it hands the browser serves /ui and an asset of it, the sign-in
# route the page calls (POST /v2/login) refuses a wrong password and, with the ui_username of the Secret litellm and the
# password the task puts on the clipboard, which the Deployment passes as UI_USERNAME and UI_PASSWORD, hands out a session;
# with that session's key alone, the spend log is readable and the
# routes the page calls change a budget row's amount (/budget/update) and an app key's max_budget (/key/update), the
# latter once with that field alone and once as the page's key form sends it: the whole form, with the key's metadata
# resent as the form's text, its models, its period and its parallel limit, and its allowed routes left out as the form
# does when they are unchanged; the key keeps enable_prompt_caching in its metadata, its models and its routes after
# each, and `mise run litellm:keys --plan` lists the amounts beside the table's as kept and no change. The session's expiry, which the key and
# its token carry, is printed.
# The task ends with the cell, and the clipboard is empty then. The Kustomization litellm is suspended meanwhile, so that
# it does not restore the table, and resumed on every exit after the table is restored.
# Proves the unproven of platform#903: the page loads and signs in under the pod's read-only root and keeps a key's fields.
set -euo pipefail
# No value of this cell reaches a trace.
{ set +x; } 2>/dev/null
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=port_forward_admin.sh
source "$(dirname "${BASH_SOURCE[0]}")/port_forward_admin.sh"
# shellcheck source=desktop_stand_ins.sh
source "$(dirname "${BASH_SOURCE[0]}")/desktop_stand_ins.sh"
# The tasks fall back to the PC's kubeconfig, so the job's cluster is named for them.
export KUBECONFIG="$HOME/.kube/config"
namespace="$LITELLM_NAMESPACE"
app_alias=presentator
forward="" local_port="" session_key="" app_key="" table_original="" budget_made=""
stand_ins="$RUNNER_TEMP/litellm-ui-stand-ins"
clipboard="$stand_ins/clipboard" browser_address="$stand_ins/address"
# Removes what the cell made on every exit: the key, the session's key and the budget, then the port-forward the
# deletions need and the table, and last resumes the Kustomization, which restores what Flux owns.
cleanup() {
  local cell_status=$?
  if [ -n "$local_port" ]; then
    [ -z "$app_key" ] || attempt admin /key/delete "$(KEY="$app_key" yq --null-input --output-format json --indent 0 '{"keys": [strenv(KEY)]}')"
    [ -z "$session_key" ] || attempt admin /key/delete "$(KEY="$session_key" yq --null-input --output-format json --indent 0 '{"keys": [strenv(KEY)]}')"
    [ -z "$budget_made" ] || attempt admin /budget/delete "$(ID="$budget_made" yq --null-input --output-format json --indent 0 '{"id": strenv(ID)}')"
  fi
  if [ -n "$forward" ]; then
    kill "$forward" 2>/dev/null || true
    wait "$forward" 2>/dev/null || true
    if [ -s "$clipboard" ]; then
      echo "::error::the clipboard still holds the password after the task ended"
      deletion_failures=$((deletion_failures + 1))
    fi
  fi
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

# The page's credentials are the Secret litellm's ui_username and ui_password, which the pod reads as UI_USERNAME and
# UI_PASSWORD; the job's stand-in for platform-secrets gave them random values.
ui_username="$(litellm_secret_value ui_username)"
ui_password="$(litellm_secret_value ui_password)"
[ -n "$ui_username" ] && [ -n "$ui_password" ] || fail "the Secret litellm holds no ui_username or ui_password"
echo "::add-mask::$ui_password"

# The task opens the page: it forwards the Service to the loopback at its own port, puts the password on the clipboard and
# hands the browser the address. The cell's clipboard and browser are files; the master key, which the deletions need, is
# read apart from the task.
mkdir -p "$stand_ins"
write_desktop_stand_ins "$stand_ins"
read_master_key
STAND_INS="$stand_ins" PATH="$stand_ins:$PATH" "$(dirname "${BASH_SOURCE[0]}")/../../scripts/litellm_ui.sh" \
  >"$RUNNER_TEMP/litellm-ui.log" 2>&1 &
forward=$!
for _ in $(seq 60); do
  [ -s "$browser_address" ] && break
  kill -0 "$forward" 2>/dev/null || fail "litellm:ui ended before it opened the page: $(cat "$RUNNER_TEMP/litellm-ui.log")"
  sleep 1
done
[ -s "$browser_address" ] || fail "litellm:ui did not open the page within 60 seconds: $(cat "$RUNNER_TEMP/litellm-ui.log")"
service_port="$(kubectl --namespace "$namespace" get service litellm -o jsonpath='{.spec.ports[0].port}')"
[[ "$(<"$browser_address")" =~ ^http://127\.0\.0\.1:([0-9]+)/ui$ ]] && local_port="${BASH_REMATCH[1]}" ||
  fail "litellm:ui handed the browser $(<"$browser_address"), no address of /ui on 127.0.0.1"
[ "$local_port" = "$service_port" ] || fail "litellm:ui forwards to port $local_port, not the Service's port $service_port"
[ "$(<"$clipboard")" = "$ui_password" ] || fail "the clipboard does not hold the Secret's ui_password"
grep -qF -- "$ui_username" "$RUNNER_TEMP/litellm-ui.log" || fail "litellm:ui does not print the username"
! grep -qF -- "$ui_password" "$RUNNER_TEMP/litellm-ui.log" || fail "litellm:ui printed the password"
echo "litellm:ui forwards the Service to 127.0.0.1:$local_port, hands the browser /ui there and puts the password on the clipboard"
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
[ -n "$session_expires" ] && [ "$session_expires" != null ] || fail "the page's session key records no expiry"
echo "the page's session key expires at $session_expires; its token at $(date --utc --date "@$(jwt_claim "$token" exp)" +%FT%TZ)"
echo "a wrong password is refused with 401 and the Secret's username and password sign in"
api "$session_key" /spend/logs >/dev/null || fail "the page's session key cannot read the spend log"
echo "the session's key reads the spend log"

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
new_budget=77 new_key_budget=8 form_key_budget=9
api "$session_key" /budget/update "$(ID="$budget_id" AMOUNT="$new_budget" yq --null-input --output-format json --indent 0 \
  '{"budget_id": strenv(ID), "max_budget": (strenv(AMOUNT) | to_number)}')" >/dev/null
equal_numbers "$(admin /budget/list | yq --input-format json ".[] | select(.budget_id == \"$budget_id\") | .max_budget")" "$new_budget" ||
  fail "the page's route did not set the budget row's amount to $new_budget"
echo "the session's key set the budget row's amount to $new_budget"
# edit_key <description> <JSON body> <amount>: sends the body to /key/update with the session's key and expects the amount,
# with the key keeping enable_prompt_caching, its models, its routes, its period and its parallel limit.
edit_key() {
  api "$session_key" /key/update "$2" >/dev/null
  equal_numbers "$(key_field max_budget)" "$3" || fail "$1 did not set the key's max_budget to $3"
  [ "$(key_field metadata.enable_prompt_caching)" = true ] || fail "$1 made the key lose enable_prompt_caching"
  [ "$(key_list models)" = "$expected_models" ] && [ "$(key_list allowed_routes)" = "$expected_routes" ] ||
    fail "$1 changed the key's models or routes: $(key_list models) $(key_list allowed_routes)"
  [ "$(key_field budget_duration)" = "$period" ] && equal_numbers "$(key_field max_parallel_requests)" "$parallel" ||
    fail "$1 changed the key's period or parallel limit"
  echo "$1 set the key's max_budget to $3; the key keeps enable_prompt_caching, its models, its routes, its period and its parallel limit"
}
edit_key "the max_budget field alone" "$(KEY="$app_key" AMOUNT="$new_key_budget" yq --null-input --output-format json --indent 0 \
  '{"key": strenv(KEY), "max_budget": (strenv(AMOUNT) | to_number)}')" "$new_key_budget"
# The key form of the page (KeyEditView's submit and handleKeyUpdate in LiteLLM v1.106.6's dashboard source) sends the key
# as it read it: its alias, models, amount, period, parallel limit and unset limits, enable_prompt_caching and
# throttle_on_budget_exceeded as fields of their own, and its metadata, shown to the operator as text and sent back as an
# object, tags aside; allowed_routes and end_user_budget_id only when changed, and so not here.
form_body="$(admin "/key/info?key=$app_key" | KEY="$app_key" AMOUNT="$form_key_budget" yq --input-format json --output-format json --indent 0 '
  .info as $key | {"key": strenv(KEY), "key_alias": $key.key_alias, "models": $key.models,
  "max_budget": (strenv(AMOUNT) | to_number), "budget_duration": $key.budget_duration,
  "max_parallel_requests": $key.max_parallel_requests, "tpm_limit": $key.tpm_limit, "rpm_limit": $key.rpm_limit,
  "tpd_limit": $key.tpd_limit, "throttle_on_budget_exceeded": ($key.metadata | pick(["throttle_on_budget_exceeded"]) | .throttle_on_budget_exceeded == true),
  "enable_prompt_caching": ($key.metadata | pick(["enable_prompt_caching"]) | .enable_prompt_caching == true),
  "metadata": ($key.metadata | del(.tags))}')"
edit_key "the page's key form" "$form_body" "$form_key_budget"

plan="$(mise run litellm:keys --plan 2>&1)" && plan_status=0 || plan_status=$?
# Exit 0 or 2 both pass: the page's form may leave a field other than the amounts differing, which is a change; the amounts are the cell's subject.
[ "$plan_status" != 1 ] || fail "litellm:keys --plan failed: $plan"
person_table="$(yq '.person_budget' <<<"$table_original")" key_table="$(yq ".apps.$app_alias.budget" <<<"$table_original")"
grep -Eq "^litellm:keys: kept budget $budget_id max_budget $new_budget(\.0)?, keys\.yaml $person_table\$" <<<"$plan" &&
  grep -Eq "^litellm:keys: kept key $app_alias max_budget $form_key_budget(\.0)?, keys\.yaml $key_table\$" <<<"$plan" &&
  ! grep -Eq "^litellm:keys: (budget $budget_id|key $app_alias) max_budget .* -> " <<<"$plan" || fail "--plan did not list both amounts as kept, or lists one as a change: $plan"
echo "litellm:keys --plan lists both amounts beside the table's as kept and none as a change"
