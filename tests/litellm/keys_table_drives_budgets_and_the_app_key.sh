#!/usr/bin/env bash
# Spec: OPS-13, OPS-14, OPS-16, OPS-26, OPS-43, OPS-45, OPS-47, OPS-51, OPS-55.
# In k3d: the table in the ConfigMap litellm-keys drives LiteLLM's person budget, one budget per member of the realm
# group /agents and the app keys through `mise run litellm:keys` and `mise run litellm:key`: --plan lists the differences, exits 2 and changes no row; a row
# without a key is named and the run ends 1; the table's other fields reach a key the command did not make and a second
# run changes nothing, caching included: a key whose row leaves `prompt_caching` out has LiteLLM's prompt caching on, a row with
# `prompt_caching: false` turns it off and a change back on again, each changing that field alone; an amount set in
# LiteLLM's page, on the person budget or a key, stays, is listed beside the table's amount and counted, and a changed
# table amount changes no row; the person budget starts at its declared
# number under the id LiteLLM's configuration names, which its kept line shows; each agent has a budget named by its client id with the table's
# agent_budget and period, and its customer row on it; litellm:key registers the value of the app's Secret so that it
# passes the front, a second run reports unchanged, and a changed value, one without sk-, a missing key and an app
# outside the table are refused and change no row; with --replace a changed value replaces the old one, which the front
# then refuses while it admits the new one, with the old key's amount, and a second run reports unchanged; no output holds
# a value, the master key or the value's sha256. The rows carry the models LiteLLM lists and the routes the front's
# rules name, read from their owners.
# Last, `mise run litellm:reset-agent`: an agent whose spend is past its own budget is refused by LiteLLM, is answered
# once the task and LiteLLM's reset job have run, another agent's spend and reset stay, the agent's budget keeps its
# amount and its row, and the budget's next reset is the first of the next month.
# The Kustomizations litellm and platform-secrets are suspended meanwhile, so that neither restores the table or the
# Secret hopin, and resumed on every exit.
set -euo pipefail
# No value of this cell reaches a trace.
{ set +x; } 2>/dev/null
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=end_user_call.sh
source "$(dirname "${BASH_SOURCE[0]}")/end_user_call.sh"
# shellcheck source=port_forward_admin.sh
source "$(dirname "${BASH_SOURCE[0]}")/port_forward_admin.sh"
# The tasks fall back to the PC's kubeconfig, so the job's cluster is named for them.
export KUBECONFIG="$HOME/.kube/config"
namespace="$LITELLM_NAMESPACE"
app_namespace="$APP_NAMESPACE"
aliases=(hopin presentator songmaker agent-cell)
forward="" local_port="" master_key=""
clear_secret_key() {
  kubectl --namespace "$app_namespace" patch secret "$app_namespace" --type merge --patch '{"data":{"litellm_key":null}}' >/dev/null
}
# delete_agent_rows: deletes every customer row, which the cell expects to be its own, and then the agents' budgets.
delete_agent_rows() {
  local customers agent_budget_id
  customers="$(admin /customer/list | yq --input-format json --output-format json --indent 0 '{"user_ids": [.[].user_id]}')"
  [ "$customers" = '{"user_ids":[]}' ] || admin /customer/delete "$customers" >/dev/null
  for agent_budget_id in "${agents[@]}"; do
    admin /budget/delete "$(ID="$agent_budget_id" yq --null-input --output-format json --indent 0 '{"id": strenv(ID)}')" >/dev/null
  done
}
# Removes what the cell added on every exit: its keys, the agents' rows and budgets, the person budget, the Secret's key
# and the table, then stops the port-forward the deletions need and resumes both Kustomizations, which restore what Flux
# owns.
cleanup() {
  local cell_status=$? alias
  delete_object --namespace "$app_namespace" delete pod keys-client --ignore-not-found --wait --timeout=2m
  delete_object --namespace "$app_namespace" delete secret keys-client-header --ignore-not-found
  if [ -n "$local_port" ]; then
    attempt delete_agent_rows
    for alias in "${aliases[@]}"; do
      attempt admin /key/delete "$(ALIAS="$alias" yq --null-input --output-format json --indent 0 '{"key_aliases": [strenv(ALIAS)]}')"
    done
    attempt admin /budget/delete "$(ID="$budget_id" yq --null-input --output-format json --indent 0 '{"id": strenv(ID)}')"
  fi
  [ -z "$forward" ] || kill "$forward" 2>/dev/null || true
  attempt clear_secret_key
  [ -z "$table_original" ] || attempt set_table "$table_original"
  attempt flux resume kustomization litellm
  attempt flux resume kustomization platform-secrets --namespace flux-system
  end_deletions "$cell_status"
}
table_original="" budget_id="" agents=()
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
kubectl --namespace "$KEYCLOAK_NAMESPACE" wait job/config-cli --for=condition=Complete --timeout=5m
for deployment in litellm litellm-front; do
  kubectl --namespace "$namespace" rollout status "deployment/$deployment" --timeout=5m
done

table_original="$(kubectl --namespace "$namespace" get configmap litellm-keys -o jsonpath='{.data.keys\.yaml}')"
period="$(yq '.period' <<<"$table_original")"
person_budget="$(yq '.person_budget' <<<"$table_original")"
agent_budget="$(yq '.agent_budget' <<<"$table_original")"
# The realm file owns who is an agent: the service accounts of its users in /agents, named by their client ids.
mapfile -t agents < <(yq '.users[] | select(.groups[]? == "/agents") | .serviceAccountClientId' "$REALM_FILE")
[ "${#agents[@]}" -ge 2 ] || fail "the realm file names fewer than two agents"
config_map="$(kubectl --namespace "$namespace" get deployment litellm \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')"
budget_id="$(kubectl --namespace "$namespace" get configmap "$config_map" -o jsonpath='{.data.config\.yaml}' |
  yq '.litellm_settings.max_end_user_budget_id')"
front_port="$(kubectl --namespace "$namespace" get service litellm-front -o jsonpath='{.spec.ports[0].port}')"
front_url="http://litellm-front.$namespace.svc.cluster.local:$front_port"

forbidden=()
open_port_forward litellm-keys-port-forward.log
gateway_port="$local_port"
flux suspend kustomization litellm
flux suspend kustomization platform-secrets --namespace flux-system
# The empty copy of a fresh claim: LiteLLM migrates when it starts, so the budget list answers once it has.
for _ in $(seq 60); do admin /budget/list >/dev/null 2>&1 && break; sleep 2; done
[ "$(admin /budget/list | yq --input-format json 'length')" = 0 ] || fail "the cell expects a LiteLLM without budgets"

# forbid <value>: no output of a task may hold the value or its sha256.
forbid() {
  local hash
  hash="$(printf '%s' "$1" | sha256sum)"
  forbidden+=("$1" "${hash%% *}")
}
forbid "$master_key"
# run_task <case name> <expected exit> <task argument>...: runs the task, which must end as expected; its output is
# checked for a value before anything of it is printed.
run_task() {
  local case_name="$1" expected="$2" task_status=0 value
  shift 2
  output="$(mise run "$@" 2>&1)" || task_status=$?
  for value in "${forbidden[@]}"; do
    case "$output" in *"$value"*) fail "$case_name: the output of $* holds a value, the master key or a value's sha256" ;; esac
  done
  [ "$task_status" = "$expected" ] || fail "$case_name: $* ended $task_status, not $expected: $output"
}
# snapshot: the app rows' fields and hashes, sorted, as one JSON line.
snapshot() {
  admin '/key/list?return_full_object=true&size=100' | yq --input-format json --output-format json --indent 0 '
    [.keys[] | select(.key_alias == "hopin" or .key_alias == "presentator" or .key_alias == "songmaker") |
    pick(["key_alias", "token", "max_budget", "budget_duration", "max_parallel_requests", "models", "allowed_routes", "budget_reset_at"])] |
    sort_by(.key_alias)'
}
# row <alias> <field>: a field of the app's row.
row() {
  admin '/key/list?return_full_object=true&size=100' |
    yq --input-format json ".keys[] | select(.key_alias == \"$1\") | .$2"
}

# row_list <alias> <field>: a list field of the app's row, sorted and joined.
row_list() {
  admin '/key/list?return_full_object=true&size=100' |
    yq --input-format json ".keys[] | select(.key_alias == \"$1\") | .$2 | sort | join(\",\")"
}
# The owners of the rows' models and routes: what LiteLLM lists, and the paths the front's rules match.
expected_models="$(admin /v1/models | yq --input-format json '[.data[].id] | sort | join(",")')"
front_routes_map="$(kubectl --namespace "$namespace" get deployment litellm-front \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="routes")].configMap.name}')"
expected_routes="$(kubectl --namespace "$namespace" get configmap "$front_routes_map" -o jsonpath='{.data.route\.yml}' |
  grep -o 'Path([`][^`]*[`])' | sed 's/^Path([`]//; s/[`])$//' | sort | paste -sd,)"
[ -n "$expected_models" ] && [ -n "$expected_routes" ] || fail "LiteLLM lists no model or the front's rules name no route"

# equal_numbers <a> <b>: whether two numbers are equal as numbers, however each is written.
equal_numbers() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a != "" && b != "" && a + 0 == b + 0) }'; }

# The table without hopin and personas, whose keys do not exist yet; rows made with the master key stand in for the
# loaded copy, with amounts other than the table's, as set in LiteLLM's page.
person_live=99 presentator_live=7 songmaker_live=3
set_table "$(yq 'del(.apps.hopin, .apps.personas)' <<<"$table_original")"
admin /budget/new "$(ID="$budget_id" LIVE="$person_live" yq --null-input --output-format json --indent 0 \
  '{"budget_id": strenv(ID), "max_budget": (strenv(LIVE) | to_number), "budget_duration": "1d"}')" >/dev/null
admin /key/generate "{\"key_alias\": \"presentator\", \"max_budget\": $presentator_live, \"budget_duration\": \"1d\", \"max_parallel_requests\": 2}" >/dev/null
admin /key/generate "{\"key_alias\": \"songmaker\", \"max_budget\": $songmaker_live}" >/dev/null
before="$(snapshot)"

# kept_line <kind> <subject> <live amount> <table amount>: whether the output lists the live amount beside the table's.
kept_line() { grep -Eq "^litellm:keys: kept $1 $2 max_budget $3(\.0)?, keys\.yaml $4\$" <<<"$output"; }
run_task plan 2 litellm:keys --plan
kept_line budget "$budget_id" "$person_live" "$person_budget" &&
  kept_line key presentator "$presentator_live" "$(yq '.apps.presentator.budget' <<<"$table_original")" &&
  kept_line key songmaker "$songmaker_live" "$(yq '.apps.songmaker.budget' <<<"$table_original")" &&
  grep -q '^litellm:keys: 3 amounts differ from keys.yaml and stay$' <<<"$output" ||
  fail "--plan did not list the live amounts beside the table's and count them: $output"
! grep -Eq "^litellm:keys: (budget $budget_id|key (presentator|songmaker)) max_budget .* -> " <<<"$output" || fail "--plan lists an amount as a change: $output"
[ "$(snapshot)" = "$before" ] || fail "--plan changed a row"
equal_numbers "$(admin /budget/list | yq --input-format json ".[] | select(.budget_id == \"$budget_id\") | .max_budget")" "$person_live" ||
  fail "--plan changed the person budget"
echo "--plan lists the differences and the live amounts beside the table's, exits 2 and changes no row"

run_task apply 0 litellm:keys
run_task second-apply 0 litellm:keys
grep -q ' 0 changes made' <<<"$output" || fail "a second run did not print 0 changes: $output"
run_task second-plan 0 litellm:keys --plan
grep -q '^litellm:keys: 3 amounts differ from keys.yaml and stay$' <<<"$output" || fail "the live amounts are not counted after the run: $output"
equal_numbers "$(row presentator max_budget)" "$presentator_live" && equal_numbers "$(row songmaker max_budget)" "$songmaker_live" ||
  fail "the run wrote the table's amount over a key's live amount"
for alias in presentator songmaker; do
  equal_numbers "$(row "$alias" max_parallel_requests)" "$(ALIAS="$alias" yq '.apps[strenv(ALIAS)].parallel' <<<"$table_original")" &&
    [ "$(row "$alias" budget_duration)" = "$period" ] || fail "$alias's row is not the table's"
  [ "$(row "$alias" metadata.enable_prompt_caching)" = true ] || fail "$alias's key does not have prompt caching on by default"
  [ "$(row_list "$alias" models)" = "$expected_models" ] && [ "$(row_list "$alias" allowed_routes)" = "$expected_routes" ] ||
    fail "$alias's row holds other models or routes than LiteLLM lists and the front's rules name"
done
budget_row="$(admin /budget/list | yq --input-format json ".[] | select(.budget_id == \"$budget_id\")")"
equal_numbers "$(yq '.max_budget' <<<"$budget_row")" "$person_live" && [ "$(yq '.budget_duration' <<<"$budget_row")" = "$period" ] ||
  fail "the person budget $budget_id is not at its live amount $person_live per $period"
echo "the table's other fields reach keys the command did not make and the person budget, the live amounts stay; a second run changes nothing"

# Each member of /agents has the budget named by its client id with the table's amount and period, and exactly one
# customer row on it.
# budget_field <budget id> <field>: a field of the budget's row.
budget_field() { admin /budget/list | yq --input-format json ".[] | select(.budget_id == \"$1\") | .$2"; }
# customer_on <budget id> <field>: a field of the customer rows on the budget, one line each.
customer_on() { admin /customer/list | yq --input-format json ".[] | select(.budget_id == \"$1\") | .$2"; }
for agent in "${agents[@]}"; do
  equal_numbers "$(budget_field "$agent" max_budget)" "$agent_budget" && [ "$(budget_field "$agent" budget_duration)" = "$period" ] ||
    fail "the budget $agent is not the table's $agent_budget per $period"
  [ "$(customer_on "$agent" user_id | grep -c .)" = 1 ] || fail "$agent has not exactly one customer row on its budget"
done
echo "each member of /agents has a budget named by its client id with the table's amount and period and one customer row on it"

# A row that opts out turns its key's prompt caching off and nothing else; a change back turns it on; a second run changes
# nothing.
caching_table() { yq "del(.apps.hopin, .apps.personas) | .apps.songmaker.prompt_caching = $1" <<<"$table_original"; }
set_table "$(caching_table false)"
run_task caching-opt-out-plan 2 litellm:keys --plan
grep -q '^litellm:keys: key songmaker enable_prompt_caching true -> false$' <<<"$output" || fail "--plan did not list the opt-out: $output"
run_task caching-opt-out 0 litellm:keys
[ "$(grep -c '^litellm:keys: key ' <<<"$output")" = 1 ] || fail "the opt-out changed more than one field: $output"
[ "$(row songmaker metadata.enable_prompt_caching)" = false ] && [ "$(row presentator metadata.enable_prompt_caching)" = true ] ||
  fail "the opt-out did not reach songmaker's key alone"
run_task caching-opt-out-again 0 litellm:keys
grep -q ' 0 changes made' <<<"$output" || fail "a second run after the opt-out changed a key: $output"
set_table "$(caching_table true)"
run_task caching-opt-in 0 litellm:keys
[ "$(grep -c '^litellm:keys: key ' <<<"$output")" = 1 ] && [ "$(row songmaker metadata.enable_prompt_caching)" = true ] ||
  fail "an opt-in did not turn caching on again for songmaker's key alone: $output"
echo "a row with prompt_caching false turns its key's caching off, a change back turns it on, each changing that field alone and a second run nothing"

# A changed table amount changes no row, lists the live amount beside it, and the period's reset stays.
reset_before="$(row presentator budget_reset_at)"
[[ $reset_before =~ ^[0-9]{4}- ]] || fail "presentator's row has no reset time: '$reset_before'"
raised="$(yq '.apps.presentator.budget + 1' <<<"$table_original")"
set_table "$(RAISED="$raised" yq 'del(.apps.hopin, .apps.personas) | .apps.presentator.budget = (strenv(RAISED) | to_number)' <<<"$table_original")"
run_task budget-change 0 litellm:keys
grep -q ' 0 changes made$' <<<"$output" && kept_line key presentator "$presentator_live" "$raised" ||
  fail "a changed table amount was written or not listed beside the live one: $output"
equal_numbers "$(row presentator max_budget)" "$presentator_live" && [ "$(row presentator budget_reset_at)" = "$reset_before" ] ||
  fail "the changed table amount reached presentator's row, or the reset moved from $reset_before"
echo "a changed table amount changes no row and the reset stays"

# A row without a key is named, the run ends 1 and the other rows are still followed.
set_table "$table_original"
run_task row-without-key 1 litellm:keys
grep -q 'key hopin: none; run mise run litellm:key hopin' <<<"$output" || fail "the row without a key is not named: $output"
equal_numbers "$(row presentator max_budget)" "$presentator_live" && equal_numbers "$(row songmaker max_budget)" "$songmaker_live" ||
  fail "the run that named hopin's missing key wrote a key's live amount over"
echo "a row without a key is named, the run ends 1 and the other rows keep their live amounts"

# litellm:key registers the value of the app's Secret; the Secret takes its key by stdin, so no argument holds it.
app_key="sk-$(openssl rand -hex 24)"
forbid "$app_key"
put_secret_key() {
  printf '{"data":{"litellm_key":"%s"}}' "$(printf '%s' "$1" | base64 --wrap=0)" |
    kubectl --namespace "$app_namespace" patch secret "$app_namespace" --type merge --patch-file /dev/stdin >/dev/null
}
put_secret_key "$app_key"
run_task registration 0 litellm:key hopin
equal_numbers "$(row hopin max_budget)" "$(yq '.apps.hopin.budget' <<<"$table_original")" || fail "hopin's new key does not start at the table's amount"
set_table "$(yq 'del(.apps.personas)' <<<"$table_original")"
run_task after-registration 0 litellm:keys --plan
grep -q ' 0 changes planned' <<<"$output" || fail "the new row differs from the table: $output"
# front_status <key>: the status the front gives a Pod in the app's namespace for GET /v1/models with the key. The header
# line reaches curl as a file of a Secret mounted in the Pod, so neither the Pod's arguments nor its stored specification
# hold the value, and the Secret takes it by stdin.
front_status() {
  local pod
  pod="${CLIENT_POD//@NAME@/keys-client}"
  pod="${pod//@IMAGE@/$CLIENT_IMAGE}"
  kubectl --namespace "$app_namespace" delete secret keys-client-header --ignore-not-found >/dev/null
  printf '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"keys-client-header"},"data":{"header":"%s"}}' \
    "$(printf 'Authorization: Bearer %s\n' "$1" | base64 --wrap=0)" |
    kubectl --namespace "$app_namespace" create -f - >/dev/null
  pod="$(URL="$front_url/v1/models" yq '
    .spec.volumes = [{"name": "header", "secret": {"secretName": "keys-client-header", "defaultMode": 292}}] |
    .spec.containers[0].volumeMounts = [{"name": "header", "mountPath": "/header", "readOnly": true}] |
    .spec.containers[0].args = ["--silent", "--output", "/dev/null", "--write-out", "%{http_code}",
    "--max-time", "10", "--retry", "5", "--retry-connrefused", "--retry-delay", "2", "--retry-max-time", "30",
    "--header", "@/header/header", strenv(URL)]' <<<"$pod")"
  printf '%s\n' "$pod" | kubectl --namespace "$app_namespace" create -f - >/dev/null
  kubectl --namespace "$app_namespace" wait pod/keys-client --timeout=3m \
    --for=jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}' >/dev/null
  kubectl --namespace "$app_namespace" logs pod/keys-client
  kubectl --namespace "$app_namespace" delete pod keys-client --wait --timeout=2m >/dev/null
}
client_status="$(front_status "$app_key")"
[ "$client_status" = 200 ] || fail "the front answered a Pod in $app_namespace with $client_status, not 200, for the registered value"
echo "litellm:key makes the row with the table's fields and a Pod in $app_namespace gets 200 from the front with the value"

run_task unchanged 0 litellm:key hopin
grep -q 'hopin unchanged' <<<"$output" || fail "a second litellm:key did not print unchanged: $output"
before="$(snapshot)"

# Each refusal changes no row.
other_key="sk-$(openssl rand -hex 24)"
forbid "$other_key"
put_secret_key "$other_key"
run_task changed-value 1 litellm:key hopin
grep -q 'another key value holds the alias hopin; nothing changed; run again with --replace to replace it' <<<"$output" ||
  fail "a changed value was not refused as such, naming --replace: $output"
no_prefix_key="no-prefix-$(openssl rand -hex 24)"
forbid "$no_prefix_key"
put_secret_key "$no_prefix_key"
run_task no-prefix 1 litellm:key hopin
grep -q 'starting with sk-' <<<"$output" || fail "a value without sk- was not refused as such: $output"
clear_secret_key
run_task no-key 1 litellm:key hopin
grep -q 'has no litellm_key' <<<"$output" || fail "a Secret without the key was not refused as such: $output"
run_task outside-table 1 litellm:key not-in-the-table
grep -q 'has no row in the table' <<<"$output" || fail "an app outside the table was not refused as such: $output"
[ "$(snapshot)" = "$before" ] || fail "a refusal changed a row"
echo "a changed value, one without sk-, a Secret without the key and an app outside the table are refused and change no row"

# With --replace the changed value takes the alias: the old value is refused at the front, the new one admitted, the row
# carries the old key's amount and the table's other fields, and a second run changes nothing.
put_secret_key "$other_key"
hopin_live=4
admin /key/update "{\"key\": \"$(printf '%s' "$app_key" | sha256sum | cut -d ' ' -f 1)\", \"max_budget\": $hopin_live}" >/dev/null
run_task replacement 0 litellm:key hopin --replace
grep -q '^litellm:key: hopin replaced$' <<<"$output" || fail "the alias was not reported as replaced: $output"
[ "$(front_status "$app_key")" = 401 ] || fail "the front admitted the old value after the replacement"
[ "$(front_status "$other_key")" = 200 ] || fail "the front refused the new value after the replacement"
equal_numbers "$(row hopin max_budget)" "$hopin_live" &&
  equal_numbers "$(row hopin max_parallel_requests)" "$(yq '.apps.hopin.parallel' <<<"$table_original")" &&
  [ "$(row hopin budget_duration)" = "$period" ] || fail "the replacing key is not the table's row"
run_task replacement-unchanged 0 litellm:key hopin --replace
grep -q '^litellm:key: hopin unchanged$' <<<"$output" || fail "a second --replace did not print unchanged: $output"
run_task after-replacement 0 litellm:keys --plan
grep -q ' 0 changes planned' <<<"$output" || fail "the replacing key differs from the table: $output"
echo "--replace deletes the old value and registers the Secret's: the front refuses the old one and admits the new one, with the old key's amount, and a second run is unchanged"
echo "no output of any run holds a key's value, the master key or a value's sha256"

# An agent past its own budget is refused by LiteLLM; the reset task and LiteLLM's reset job, which runs about every ten
# minutes, bring its spend to 0 and move its budget's reset to the first of the next month, and the agent is answered; a
# second agent's spend and reset, and the first one's amount and row, stay. The second agent's spend is past the person
# budget and within its own, so that its answer shows its own amount in force. The rows are moved to spend as the loaded
# copy has it. A mocked call is billed like any other and LiteLLM's spend writer adds its cost to the customer row within
# minutes, so the second agent's row is compared before it makes a successful call.
stuck="${agents[0]}" other="${agents[1]}"
stuck_fingerprint="$(customer_on "$stuck" user_id)" other_fingerprint="$(customer_on "$other" user_id)"
admin /customer/delete "$(FP="$stuck_fingerprint $other_fingerprint" yq --null-input --output-format json --indent 0 '{"user_ids": (strenv(FP) | split(" "))}')" >/dev/null
# The person budget is set to the table's amount in the page's way, so that the second agent's spend is past it.
admin /budget/update "$(ID="$budget_id" AMOUNT="$person_budget" yq --null-input --output-format json --indent 0 \
  '{"budget_id": strenv(ID), "max_budget": (strenv(AMOUNT) | to_number)}')" >/dev/null
over=$((${agent_budget%.*} + 1)) between=$((${person_budget%.*} + 1))
[ "$between" -lt "${agent_budget%.*}" ] || fail "the table's person budget $person_budget leaves no spend below the agent budget $agent_budget"
for agent_row in "$stuck:$stuck_fingerprint:$over" "$other:$other_fingerprint:$between"; do
  IFS=: read -r agent fingerprint spend <<<"$agent_row"
  admin /customer/new "$(AGENT="$agent" FP="$fingerprint" SPEND="$spend" yq --null-input --output-format json --indent 0 \
    '{"user_id": strenv(FP), "budget_id": strenv(AGENT), "spend": (strenv(SPEND) | to_number)}')" >/dev/null
done
model="$(admin /v1/models | yq --input-format json '[.data[].id | select(test("^text/"))] | .[0]')"
app_key="$(admin /key/generate "$(MODEL="$model" yq --null-input --output-format json --indent 0 \
  '{"key_alias": "agent-cell", "models": [strenv(MODEL)], "metadata": {"allow_client_mock_response": true}}')" |
  yq --input-format json '.key')"
forbid "$app_key"
refused_by_end_user_limit "$stuck_fingerprint" || fail "$stuck is not refused by its own budget"
other_before="$(admin "/customer/info?end_user_id=$other_fingerprint" | yq --input-format json --output-format json --indent 0 '.')"
other_reset="$(budget_field "$other" budget_reset_at)"
stuck_amount="$(budget_field "$stuck" max_budget)"
echo "$stuck is refused by its own budget past $agent_budget"

run_task agent-reset 0 litellm:reset-agent "$stuck"
grep -q "^litellm:reset-agent: $stuck spend $over -> 0; the budget resets next at " <<<"$output" || fail "the reset did not report the spend: $output"
[ "$(admin "/customer/info?end_user_id=$stuck_fingerprint" | yq --input-format json '.spend')" = 0 ] && admitted "$stuck_fingerprint" ||
  fail "$stuck's spend is not 0 or it is not answered after the reset"
next_month="$(date -u -d "$(date -u +%Y-%m-01) +1 month" +%Y-%m-%dT%H:%M:%S)"
[[ "$(budget_field "$stuck" budget_reset_at)" == "$next_month"* ]] || fail "$stuck's next reset is not $next_month: $(budget_field "$stuck" budget_reset_at)"
equal_numbers "$(budget_field "$stuck" max_budget)" "$stuck_amount" && [ "$(customer_on "$stuck" user_id)" = "$stuck_fingerprint" ] ||
  fail "$stuck's amount or row changed by the reset"
[ "$(admin "/customer/info?end_user_id=$other_fingerprint" | yq --input-format json --output-format json --indent 0 '.')" = "$other_before" ] ||
  fail "$other's customer row changed by $stuck's reset"
[ "$(budget_field "$other" budget_reset_at)" = "$other_reset" ] || fail "$other's budget_reset_at changed by $stuck's reset"
admitted "$other_fingerprint" || fail "$other is not answered under its own amount after $stuck's reset"
echo "after the task and one reset job $stuck is answered with spend 0 and its next reset on $next_month; $other's spend and reset are unchanged and $other is answered"
