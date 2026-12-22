#!/usr/bin/env bash
# The commands behind `mise run litellm:keys`, `mise run litellm:key`, `mise run litellm:admin` and `mise run
# litellm:reset-agent`: the first two make the budgets and the app keys of LiteLLM in namespace litellm follow the table
# infrastructure/litellm/keys.yaml, which the ConfigMap litellm-keys carries; its amounts are starting amounts, written
# only when a budget or key is made, since the live ones are set in LiteLLM's own page.
#   scripts/litellm_keys.sh keys [--plan]  sends only the fields that differ, never an amount of a budget or key that
#                                          exists, which stays as the page has it and is listed beside the table's amount
#                                          where they differ; --plan writes nothing and exits 0 with no change, 2 with
#                                          changes, 1 on a failure or a table row without a key; each member of the realm
#                                          group /agents gets the budget named by its client id, made with the table's
#                                          agent_budget only when it does not exist, and its customer row linked to it, by a
#                                          change of budget_id alone
#   scripts/litellm_keys.sh key <app> [--replace]
#                                          registers the value of key litellm_key in Secret <app> of namespace <app> as
#                                          the key of the table's row <app>; another value under the alias is refused,
#                                          and with --replace its one key is deleted first, by its hash; the new key carries
#                                          the amount of the key it replaces; after a failed registration the alias holds no key,
#                                          and the command without --replace makes it with the table's amount; --replace refuses an alias without a key.
#   scripts/litellm_keys.sh admin <user>   puts the person on the unlimited admin budget and into the admin group of
#                                          Keycloak, each step written and read back
#   scripts/litellm_keys.sh reset-agent <agent>
#                                          asks LiteLLM to reset the budget of the agent (a member of /agents, named by its
#                                          client id) now, so that its reset job zeroes the spend of the agent's customer
#                                          row, and waits for that
# A key's value and the master key travel from kubectl's stdout through shell variables to curl's stdin, never into an
# argument, a URL, a file or a child's environment, and are never printed. A failure names the step and the HTTP
# status, never a reply body.
# Tracing would print every decoded value, so it ends before any is read, without a line of its own.
{ set +x; } 2>/dev/null
set -euo pipefail
# [!-~] must mean printable ASCII.
export LC_ALL=C
# shellcheck source=keycloak_kcadm.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak_kcadm.sh"
# shellcheck source=loopback_forward.sh
source "$(dirname "${BASH_SOURCE[0]}")/loopback_forward.sh"

namespace=litellm
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
# A kubectl call ends past the deadline, as a hung cluster would otherwise hold the command forever.
deadline=2m
# LiteLLM refuses a chosen key value that lacks this prefix or is shorter.
key_prefix=sk-
key_minimum_length=16

exec {kcadm_diagnostics_fd}>/dev/null {kcadm_update_output_fd}>/dev/null {task_stderr_fd}>&2
command_name="" task_name="" realm="" username="" reported=false
# The writes of the admin, keys and key commands, each recorded before it is sent, since an answer lost on the way leaves
# it unknown; a key registration the server answered with a failure is taken out again.
attempted=()
# What the key command's failure says of the alias it was replacing: empty unless its old key was deleted or may be.
alias_state=""
# What the key command's failure says of the way on: the same command completes a write that did not come to the
# registration.
key_way_on="the same command again completes it"
# written_list: what the admin or reset-agent command wrote or may have written.
written_list() {
  local written
  written="$(printf '%s, ' "${attempted[@]}")"
  echo "${written%, }"
}
# written_text: the list as a failure reports it, with how to finish.
written_text() { echo "written or possibly written: $(written_list); run again to complete it"; }
# key_written_text: the same for the key command, whose way to finish is the command itself.
key_written_text() { echo "${alias_state:+$alias_state; }written or possibly written: $(written_list); $key_way_on"; }
fail() {
  local suffix=""
  if [ "$command_name" = admin ] || [ "$command_name" = reset-agent ]; then
    if [ "${#attempted[@]}" = 0 ]; then suffix="; nothing changed"; else suffix="; $(written_text)"; fi
  elif [ "$command_name" = key ] && [ "${#attempted[@]}" != 0 ]; then
    suffix="; $(key_written_text)"
  fi
  reported=true
  echo "litellm:${command_name:-keys}: $1$suffix" >&2
  exit 1
}
# bounded <step> <command>...: runs the command under the deadline; fails naming the step when it fails or runs out.
bounded() {
  local step="$1" status=0
  shift
  timeout "$deadline" "$@" 2>/dev/null || status=$?
  [ "$status" != 124 ] || fail "$step did not end within $deadline, the local deadline"
  [ "$status" = 0 ] || fail "$step failed"
}
# in_cluster <step> <kubectl argument>...: kubectl's stdout; its stderr stays hidden, since a message may quote a value.
in_cluster() {
  local step="$1"
  shift
  bounded "$step" kubectl "$@"
}
# json <yq expression>...: yq over the last reply.
json() { printf '%s' "$reply" | yq --input-format json "$@"; }

scratch="$(mktemp -d)"
forwards=()
# on_exit [<exit status>]: ends the port-forwards and the Keycloak sign-in; a run that sent a write and ends without
# having said so (a signal) says so. The status is the one the command ends with, by default the one it had. It
# says so on the command's own stderr, as a signal can come while a call's redirection holds stderr. mise forwards a
# signal the process group already got, so further signals are ignored and it runs to its end: by the signal's trap
# before its exit, as a second exit during on_exit would cut it short, and by on_exit for an end no signal started.
on_exit() {
  local exit_status=${1:-$?} pid
  trap "" HUP INT TERM
  exec 2>&"$task_stderr_fd"
  if [ "$reported" = false ] && [ "$exit_status" != 0 ] && [ "${#attempted[@]}" != 0 ]; then
    case "$command_name" in
      admin | reset-agent) echo "litellm:$command_name: interrupted; $(written_text)" >&2 ;;
      key) echo "litellm:key: interrupted; $(key_written_text)" >&2 ;;
      keys) echo "litellm:keys: interrupted after a write; mise run litellm:keys --plan lists what is left" >&2 ;;
    esac
  fi
  for pid in "${forwards[@]}"; do kill "$pid" 2>/dev/null || true; done
  remove_config
  rm -rf "$scratch"
}
trap on_exit EXIT
trap 'trap "" HUP INT TERM; exit 129' HUP
trap 'trap "" HUP INT TERM; exit 130' INT
trap 'trap "" HUP INT TERM; exit 143' TERM

# quote_inner <text>: the text as the inside of a double-quoted curl config value or JSON string; the callers hold only
# printable ASCII.
quote_inner() {
  local text="${1//\\/\\\\}"
  printf '%s' "${text//\"/\\\"}"
}

# value_from_file <file>: sets value to the key in the file, which must be one printable line starting with sk-.
value_from_file() {
  [ -f "$1" ] && [ -r "$1" ] || fail "the key file cannot be read"
  value="$(<"$1")" || fail "the key file cannot be read"
  [[ $value == "$key_prefix"* && $value =~ ^[!-~]+$ ]] || fail "the key file is not one printable line starting with $key_prefix"
  [ "${#value}" -ge "$key_minimum_length" ] || fail "the key in the file is shorter than $key_minimum_length characters"
}
reply="" status="" failure=""
# request <step> <path> [<body> [discard]]: a GET without a body, a POST with one, authorized by the master key on
# curl's stdin; sets status and reply, with discard the reply goes nowhere. Returns 1 with failure naming the step and
# the status when the status is not 200.
request() {
  local step="$1" path="$2" body="${3-}" config result
  local -a sink=()
  config="header = \"Authorization: Bearer $(quote_inner "$master_key")\""
  if [ -n "$body" ]; then
    config+=$'\nheader = "Content-Type: application/json"\ndata = "'"$(quote_inner "$body")"'"'
  fi
  [ -z "${4-}" ] || sink=(--output /dev/null)
  result="$(printf '%s\n' "$config" | curl --silent --max-time 60 --config - "${sink[@]}" \
    --write-out '\n%{http_code}' "http://127.0.0.1:$local_port$path")" || result=$'\n000'
  status="${result##*$'\n'}"
  reply="${result%"$status"}"
  [ "$status" = 200 ] || {
    failure="$step answered with status $status, not 200"
    return 1
  }
}
# ask <request argument>...: request, ending the command on a failure.
ask() { request "$@" || fail "$failure"; }
# microseconds <EPOCHREALTIME value>: the instant as whole microseconds.
microseconds() { echo "${1/./}"; }

# spend_rows: a line per spend log row of a person, as read_spend_log sets it: request id, key hash, start time, status,
# spend, prompt tokens, completion tokens, cache write tokens and cache read tokens. A row's key hash is the credential
# LiteLLM takes as the key itself: a caller selects rows by it in the shell, never in an argument, and passes the rows on
# through a pipe, since a here-string longer than a pipe holds is written to a temporary file.
spend_rows=""
# read_spend_log <person>: sets spend_rows from the unfiltered spend log (its most recent rows), since the route's key
# filter would put the key's hash into curl's arguments.
read_spend_log() {
  ask "reading the spend log" /spend/logs
  spend_rows="$(PERSON="$1" json '
    .[] | select(.end_user == strenv(PERSON)) | ((.request_id // "none") | tostring) + " " + ((.api_key // "none") | tostring) + " " +
    ((.startTime // "none") | tostring) + " " + (.status // "success") + " " + ((.spend // 0) | tostring) + " " +
    ((.prompt_tokens // 0) | tostring) + " " + ((.completion_tokens // 0) | tostring) + " " + (.metadata |
    ((select(tag == "!!str") | from_json) // .) | .additional_usage_values |
    ((.cache_creation_input_tokens // 0) | tostring) + " " + ((.cache_read_input_tokens // 0) | tostring))')"
}
# await_spend_log <person> <command>...: LiteLLM writes the log in batches, so it is read again for two minutes until the
# command, which reads spend_rows, succeeds; returns 1 when it never did.
await_spend_log() {
  local person="$1"
  shift
  for _ in $(seq 12); do
    read_spend_log "$person"
    if "$@"; then return 0; fi
    sleep 10
  done
  return 1
}

# forward_to <namespace> <service> <port>: port-forwards the Service to a free local port, which it sets as forward_port.
forward_to() {
  start_forward "$1" "$2" "$3" "$scratch/forward-$2.log" || fail "kubectl port-forward to the Service $2 did not start"
  forwards+=("$forward_pid")
}
# connect: reads the master key and starts the port-forward to LiteLLM; sets master_key and local_port.
connect() {
  local secret_data port
  secret_data="$(in_cluster "reading the Secret litellm" --namespace "$namespace" get secret litellm \
    -o jsonpath='{.data.master_key}')"
  decode "$secret_data" || fail "the Secret litellm gives no readable master_key"
  master_key="$decoded"
  [ -n "$master_key" ] || fail "the Secret litellm holds an empty master_key"
  port="$(in_cluster "reading the Service litellm" --namespace "$namespace" get service litellm \
    -o jsonpath='{.spec.ports[0].port}')"
  forward_to "$namespace" litellm "$port"
  local_port="$forward_port"
}

# applied_revision: the Git revision Flux applied to the layer.
applied_revision() {
  in_cluster "reading the Kustomization litellm" --namespace flux-system get kustomization litellm \
    -o jsonpath='{.status.lastAppliedRevision}'
}
# is_number <yq tag>: whether the tag names a number.
is_number() { [ "$1" = '!!int' ] || [ "$1" = '!!float' ]; }
# check_table: refuses a table whose person budget, agent budget or any row's budget or parallel limit is no number, whose
# prompt_caching is no boolean, whose apps are no map of rows or whose names are no namespace names, naming the row; sets
# app_names, the rows' names in order.
check_table() {
  local rows name row_tag budget_tag parallel_tag caching_tag
  app_names=()
  budget_tag="$(yq '.person_budget | tag' <<<"$table")" || fail "the table is no YAML"
  is_number "$budget_tag" || fail "the table's person_budget is no number"
  budget_tag="$(yq '.agent_budget | tag' <<<"$table")"
  is_number "$budget_tag" || fail "the table's agent_budget is no number"
  rows="$(yq '.apps | select(tag == "!!map") | to_entries | sort_by(.key) | .[] | .key + " " + (.value | tag) + " " +
    ((.value | select(tag == "!!map") | .budget | tag) // "none") + " " +
    ((.value | select(tag == "!!map") | .parallel | tag) // "none") + " " +
    ((.value | select(tag == "!!map") | .prompt_caching | tag) // "none")' <<<"$table")" || fail "the table is no YAML"
  [ -n "$rows" ] || fail "the table's apps are no map with a row"
  while read -r name row_tag budget_tag parallel_tag caching_tag; do
    [[ $name =~ ^[a-z0-9-]+$ ]] || fail "the table names the app '$name', which is no namespace name"
    [ "$row_tag" = '!!map' ] || fail "the table's row $name is no map"
    is_number "$budget_tag" || fail "the table's row $name has no number budget"
    [ "$parallel_tag" = '!!int' ] || fail "the table's row $name has no whole number parallel"
    [ "$caching_tag" = '!!bool' ] || [ "$caching_tag" = none ] ||
      fail "the table's row $name has no boolean prompt_caching"
    app_names+=("$name")
  done <<<"$rows"
}

# read_table: sets table, the ConfigMap litellm-keys' table, checked, with the Git revision Flux applied to it, which is
# refused when absent or changed while the table was read, and the settings every row shares from their one owners:
# period, budget_id (litellm-config.yaml), routes (front-route.yml) and models (as LiteLLM lists them).
read_table() {
  local config_map config revision
  revision="$(applied_revision)"
  [ -n "$revision" ] || fail "the Kustomization litellm has applied no revision"
  table="$(in_cluster "reading the ConfigMap litellm-keys" --namespace "$namespace" get configmap litellm-keys \
    -o jsonpath='{.data.keys\.yaml}')"
  [ "$(applied_revision)" = "$revision" ] || fail "the Kustomization litellm applied another revision while the table was read"
  echo "litellm:$command_name: table of revision $revision"
  check_table
  period="$(yq '.period' <<<"$table")"
  [[ $period =~ ^[0-9]+[a-z]+$ ]] || fail "the table's period '$period' is not a LiteLLM duration"
  config_map="$(in_cluster "reading the Deployment litellm" --namespace "$namespace" get deployment litellm \
    -o jsonpath='{.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')"
  config="$(in_cluster "reading LiteLLM's configuration" --namespace "$namespace" get configmap "$config_map" \
    -o jsonpath='{.data.config\.yaml}')"
  budget_id="$(yq '.litellm_settings.max_end_user_budget_id' <<<"$config")"
  [[ $budget_id =~ ^[A-Za-z0-9_-]+$ ]] || fail "LiteLLM's configuration names no person budget id"
  config_map="$(in_cluster "reading the Deployment litellm-front" --namespace "$namespace" get deployment \
    litellm-front -o jsonpath='{.spec.template.spec.volumes[?(@.name=="routes")].configMap.name}')"
  routes="$(in_cluster "reading the front's routes" --namespace "$namespace" get configmap "$config_map" \
    -o jsonpath='{.data.route\.yml}' | yq --output-format json --indent 0 \
    '[.http.routers[].rule | capture("Path[(]`(?P<path>[^`]+)`[)]").path] | sort')"
  ask "listing LiteLLM's models" /v1/models
  models="$(json --output-format json --indent 0 '[.data[].id] | sort')"
  [ "$models" != "[]" ] || fail "LiteLLM lists no model"
}

# desired_key <app> [<amount as JSON>]: the key fields the table row and the shared settings make, as JSON, with the amount
# given in place of the row's budget; the table is checked.
desired_key() {
  APP="$1" AMOUNT="${2-}" PERIOD="$period" ROUTES="$routes" MODELS="$models" yq --output-format json --indent 0 '
    .apps[strenv(APP)] as $row | {"max_budget": (if strenv(AMOUNT) == "" then $row.budget else strenv(AMOUNT) | from_json end),
    "budget_duration": strenv(PERIOD),
    "max_parallel_requests": $row.parallel, "models": (strenv(MODELS) | from_json),
    "allowed_routes": (strenv(ROUTES) | from_json),
    "enable_prompt_caching": (if $row | has("prompt_caching") then $row.prompt_caching else true end)}' <<<"$table"
}
# flat <JSON object>: one "field value" line per field, a list sorted and joined and a number as a number, so that two
# objects compare by their lines.
flat() {
  printf '%s' "$1" | yq --input-format json 'to_entries | .[] | .key + " " +
    ((select(.value | tag == "!!seq") | .value | map(tostring) | sort | join(",")) // (.value | tostring))'
}
# differences <desired JSON> <found JSON or null>: sets change_fields to the JSON of the desired fields that differ
# and change_text to one line per difference, field old -> new.
differences() {
  local desired="$1" found="$2" field value flat_desired flat_found="" have_value=""
  local -A have=()
  change_fields="" change_text=""
  flat_desired="$(flat "$desired")"
  [ "$found" = null ] || flat_found="$(flat "$found")"
  while read -r field value; do
    [ -z "$field" ] || have["$field"]="$value"
  done <<<"$flat_found"
  while read -r field value; do
    have_value="${have[$field]-null}"
    [ "$have_value" != "$value" ] || continue
    change_fields+="${change_fields:+,}\"$field\":$(yq --input-format json --output-format json --indent 0 ".$field" <<<"$desired")"
    change_text+="${change_text:+$'\n'}$field $have_value -> $value"
  done <<<"$flat_desired"
  change_fields="{$change_fields}"
}
# found_keys <app>: sets key_count to the keys that hold the alias exactly and found_row to the first of them as JSON, or
# null; LiteLLM keeps enable_prompt_caching in the key's metadata, so the row carries it as a field of its own, where the
# table's fields are compared.
found_keys() {
  local holders
  ask "listing the keys of $1" "/key/list?key_alias=$1&return_full_object=true&size=100"
  holders="$(json --output-format json --indent 0 '[.keys[] | select(.key_alias == "'"$1"'")]')"
  key_count="$(yq --input-format json 'length' <<<"$holders")"
  found_row="$(yq --input-format json --output-format json --indent 0 '.[0] as $row | if $row == null then null else
    $row | .enable_prompt_caching = $row.metadata.enable_prompt_caching end' <<<"$holders")"
}
# read_budget <id>: sets found to the budget's row as JSON, or null.
read_budget() {
  ask "listing the budgets" /budget/list
  found="$(json --output-format json --indent 0 '[.[] | select(.budget_id == "'"$1"'")] | .[0]')"
}
# key_hash: the stored hash of the key found_keys found.
key_hash() { yq --input-format json '.token' <<<"$found_row"; }

# The amounts of existing budgets and keys that differ from the table's starting amount.
kept_amounts=0 kept_desired=""
# keep_amount <kind> <subject> <desired JSON> <found JSON>: sets kept_desired to the desired object without its amount,
# the only fields to compare, since an existing budget or key keeps its live amount; lists that amount beside the desired
# object's starting amount when they differ, and counts it.
keep_amount() {
  local field live starting
  kept_desired="$(yq --input-format json --output-format json --indent 0 'del(.max_budget)' <<<"$3")"
  differences "$(yq --input-format json --output-format json --indent 0 'pick(["max_budget"])' <<<"$3")" "$4"
  [ "$change_fields" != "{}" ] || return 0
  read -r field live _ starting <<<"$change_text"
  echo "litellm:keys: kept $1 $2 $field $live, keys.yaml $starting"
  kept_amounts=$((kept_amounts + 1))
}

# Each change is one write: its kind, its subject and its body. The change in change_fields and change_text is added
# after differences, and its lines are printed and counted.
change_kinds=() change_subjects=() change_bodies=()
change_lines=0
add_change() {
  local kind="$1" subject="$2" body line
  [ "$change_fields" != "{}" ] || return 0
  case "$kind" in
    budget-new | budget-update) body="{\"budget_id\":\"$subject\",${change_fields#\{}" ;;
    key-update) body="{\"key\":\"$(key_hash)\",${change_fields#\{}" ;;
    customer-new | customer-update) body="$(customer_body)" ;;
  esac
  change_kinds+=("$kind")
  change_subjects+=("$subject")
  change_bodies+=("$body")
  while IFS= read -r line; do
    echo "litellm:keys: ${kind%%-*} $subject $line"
    change_lines=$((change_lines + 1))
  done <<<"$change_text"
}

# sign_in_realm: signs kcadm in and sets realm, the realm of infrastructure/keycloak/realm.yaml, and issuer, the public
# issuer its discovery document names.
sign_in_realm() {
  realm="$(yq '.realm' "$(dirname "${BASH_SOURCE[0]}")/../infrastructure/keycloak/realm.yaml")"
  sign_in_kcadm
  forward_to keycloak keycloak http
  reply="$(curl --silent --fail --max-time 30 "http://127.0.0.1:$forward_port/realms/$realm/.well-known/openid-configuration" \
    </dev/null)" || fail "Keycloak's discovery document of the realm cannot be read"
  issuer="$(json '.issuer')"
  [[ $issuer == http*://* ]] || fail "Keycloak's discovery document names no issuer"
}
# fingerprint_of <Keycloak id>: sets fingerprint, the end user id of the person or service account; agent-runtime's
# person_fingerprint: the compact JSON of [issuer, subject], whose sha256 follows fp-.
fingerprint_of() {
  local identity
  identity="$(ISSUER="$issuer" SUBJECT="$1" yq --null-input --output-format json --indent 0 '[strenv(ISSUER), strenv(SUBJECT)]')"
  fingerprint="fp-$(printf '%s' "$identity" | sha256sum | cut -d ' ' -f 1)"
}
# read_agents: sets agent_ids, the client ids of the members of /agents, and agent_subjects, their Keycloak ids in the
# same order; a member is a service account, named by Keycloak service-account-<client id>.
read_agents() {
  local member_id member_name
  agent_ids=() agent_subjects=()
  group_members /agents id,username
  while IFS=, read -r member_id member_name; do
    [ -n "$member_id" ] || continue
    [[ $member_name =~ ^service-account-([A-Za-z0-9_-]+)$ ]] || fail "a member of /agents is no service account"
    agent_ids+=("${BASH_REMATCH[1]}")
    agent_subjects+=("$member_id")
  done <<<"$member_rows"
}

# read_customer: sets customer_row to the customer row of fingerprint as JSON, or null when LiteLLM has none; username
# names its owner in a failure.
read_customer() {
  request "reading the customer row of $username" "/customer/info?end_user_id=$fingerprint" || [ "$status" = 404 ] ||
    fail "$failure"
  if [ "$status" = 404 ]; then customer_row=null; else customer_row="$(json --output-format json --indent 0 '.')"; fi
}
# customer_body: the write of the customer row that plan_link planned: the fingerprint and the budget alone.
customer_body() { echo "{\"user_id\":\"$fingerprint\",${change_fields#\{}"; }
# plan_link <budget id>: plans the link of the customer row read by read_customer to the budget, as differences does, and
# sets link_path to its write: /customer/new for no row, /customer/update for a row, whose other fields stay, and nothing
# when the row is on the budget already.
plan_link() {
  local found_budget=null
  [ "$customer_row" = null ] || found_budget="$(yq --output-format json --indent 0 'pick(["budget_id"])' <<<"$customer_row")"
  differences "$(BUDGET="$1" yq --null-input --output-format json --indent 0 '{"budget_id": strenv(BUDGET)}')" "$found_budget"
  link_path=""
  [ "$change_fields" = "{}" ] || if [ "$customer_row" = null ]; then link_path=/customer/new; else link_path=/customer/update; fi
}
# plan_budget <budget id> <table field>: queues the budget of the table field's amount (person_budget or agent_budget) and
# the table's period, made with both when it does not exist and otherwise corrected in its period alone, so that an amount
# set in LiteLLM's page stays.
plan_budget() {
  local desired kind=budget-new
  desired="$(FIELD="$2" PERIOD="$period" yq --output-format json --indent 0 \
    '{"max_budget": .[strenv(FIELD)], "budget_duration": strenv(PERIOD)}' <<<"$table")"
  read_budget "$1"
  if [ "$found" != null ]; then
    kind=budget-update
    keep_amount budget "$1" "$desired" "$found"
    desired="$kept_desired"
  fi
  differences "$desired" "$found"
  add_change "$kind" "$1"
}
# plan_agent <client id> <Keycloak id>: queues the agent's budget, then the link of the agent's customer row to it.
plan_agent() {
  username="$1"
  fingerprint_of "$2"
  plan_budget "$1" agent_budget
  read_customer
  plan_link "$1"
  [ -z "$link_path" ] || add_change "customer-${link_path##*/}" "$1"
}

# plan_person_budget: queues the person budget.
plan_person_budget() { plan_budget "$budget_id" person_budget; }

keys_command() {
  local plan=false app desired path index not_made_index missing=0 made="" not_made=""
  case "$*" in
    "") ;;
    --plan) plan=true ;;
    *) fail "usage: scripts/litellm_keys.sh keys [--plan]" ;;
  esac
  connect
  read_table
  sign_in_realm
  read_agents

  # The person budget, each agent's budget and link, then each app in name order.
  plan_person_budget
  for index in "${!agent_ids[@]}"; do plan_agent "${agent_ids[$index]}" "${agent_subjects[$index]}"; done
  for app in "${app_names[@]}"; do
    found_keys "$app"
    if [ "$key_count" != 1 ]; then
      if [ "$key_count" = 0 ]; then
        echo "litellm:keys: key $app: none; run mise run litellm:key $app"
      else
        echo "litellm:keys: key $app: $key_count keys hold the alias, none is changed"
      fi
      missing=$((missing + 1))
      continue
    fi
    desired="$(desired_key "$app")"
    keep_amount key "$app" "$desired" "$found_row"
    differences "$kept_desired" "$found_row"
    add_change key-update "$app"
  done

  [ "$kept_amounts" = 0 ] || echo "litellm:keys: $kept_amounts amounts differ from keys.yaml and stay"
  if [ "$plan" = true ]; then
    echo "litellm:keys: $change_lines changes planned, nothing written"
    [ "$missing" = 0 ] || exit 1
    [ "$change_lines" = 0 ] || exit 2
    return 0
  fi
  for index in "${!change_kinds[@]}"; do
    case "${change_kinds[$index]}" in
      budget-new) path=/budget/new ;;
      budget-update) path=/budget/update ;;
      key-update) path=/key/update ;;
      customer-new) path=/customer/new ;;
      customer-update) path=/customer/update ;;
    esac
    attempted+=("${change_kinds[$index]%%-*} ${change_subjects[$index]}")
    if ! request "writing ${change_kinds[$index]%%-*} ${change_subjects[$index]}" "$path" "${change_bodies[$index]}" discard; then
      # The write may have reached LiteLLM before its answer was lost, so it is neither made nor not made.
      for ((not_made_index = index + 1; not_made_index < ${#change_kinds[@]}; not_made_index++)); do
        not_made+=" ${change_kinds[$not_made_index]%%-*}:${change_subjects[$not_made_index]}"
      done
      reported=true
      echo "litellm:keys: $failure; made:${made:- none}; failed: ${change_kinds[$index]%%-*}:${change_subjects[$index]};" \
        "not made:${not_made:- none}" >&2
      exit 1
    fi
    made+=" ${change_kinds[$index]%%-*}:${change_subjects[$index]}"
  done
  # Every write is answered here, so an end from now on leaves none unsaid.
  reported=true
  echo "litellm:keys: $change_lines changes made"
  [ "$missing" = 0 ] || exit 1
}

# replace_key <app>: deletes the one key found_keys found under the alias, by its hash, which cannot reach another
# alias's key; the alias holds no key afterwards, or may not when the answer is lost.
replace_key() {
  alias_state="the alias $1 may hold no key"
  attempted+=("delete of the old key of $1")
  ask "deleting the old key of $1" /key/delete "{\"keys\":[\"$(key_hash)\"]}" discard
  alias_state="the alias $1 now holds no key"
}
# register_key <app> <value> <hash> [<amount as JSON>]: makes the key with the table row's fields, the amount given in place
# of the row's budget, then reads it back as the only key of the alias, with the value's hash and those fields.
register_key() {
  local app="$1" value="$2" desired body state_before="$alias_state"
  desired="$(desired_key "$app" "${4-}")"
  body="{\"key\":\"$(quote_inner "$value")\",\"key_alias\":\"$app\",${desired#\{}"
  attempted+=("registration of the key of $app")
  alias_state="the alias $app holds no key or the new one"
  request "making the key of $app" /key/generate "$body" discard || {
    # An answered failure made no key; a lost answer leaves the registration possibly made.
    if [ "$status" != 000 ]; then
      unset 'attempted[-1]'
      alias_state="$state_before"
    fi
    fail "$failure"
  }
  # The alias holds the new key from here on, so running the command again completes nothing.
  alias_state="the alias $app was given the new key"
  key_way_on="mise run litellm:keys reports the keys of the alias and corrects their fields"
  found_keys "$app"
  [ "$key_count" = 1 ] && [ "$(key_hash)" = "$3" ] || fail "the alias $app did not read back with the registered value"
  differences "$desired" "$found_row"
  [ "$change_fields" = "{}" ] || fail "the key of $app did not read back with the table's fields"
}

key_command() {
  local app="${1-}" secret_data value value_hash table_app has_row=false replace=false verb=made carried=""
  case "$#:${2-}" in
    1:) ;;
    2:--replace) replace=true ;;
    *) fail "usage: scripts/litellm_keys.sh key <app> [--replace]" ;;
  esac
  connect
  read_table
  for table_app in "${app_names[@]}"; do
    [ "$table_app" != "$app" ] || has_row=true
  done
  [ "$has_row" = true ] || fail "$app has no row in the table"
  secret_data="$(in_cluster "reading the Secret $app" --namespace "$app" get secret "$app" \
    -o jsonpath='{.data.litellm_key}')"
  [ -n "$secret_data" ] || fail "the Secret $app has no litellm_key"
  decode "$secret_data" || fail "the litellm_key of $app is no base64"
  value="$decoded"
  [[ $value == "$key_prefix"* && $value =~ ^[!-~]+$ ]] ||
    fail "the litellm_key of $app is not one printable line starting with $key_prefix"
  [ "${#value}" -ge "$key_minimum_length" ] || fail "the litellm_key of $app is shorter than $key_minimum_length characters"
  value_hash="$(printf '%s' "$value" | sha256sum)"
  value_hash="${value_hash%% *}"

  found_keys "$app"
  case "$key_count" in
    0)
      [ "$replace" = false ] || fail "the alias $app holds no key, so --replace has no amount to carry; nothing changed; run without --replace to make it with the table's starting amount"
      ;;
    1)
      if [ "$(key_hash)" = "$value_hash" ]; then
        echo "litellm:key: $app unchanged"
        return 0
      fi
      [ "$replace" = true ] || fail "another key value holds the alias $app; nothing changed; run again with --replace to replace it"
      carried="$(yq --input-format json '.max_budget' <<<"$found_row")"
      key_way_on="the same command again completes it while the alias holds a key; when it holds none, the command without --replace makes the key with keys.yaml's amount, and the old key's max_budget was $carried, set it again in LiteLLM's page"
      replace_key "$app"
      verb=replaced
      ;;
    *) fail "$key_count keys hold the alias $app; nothing changed" ;;
  esac
  register_key "$app" "$value" "$value_hash" "$carried"
  echo "litellm:key: $app $verb"
}

# The admin budget has no limit and resets monthly; its group marks who is on it.
admin_budget=litellm-admin admin_period=1mo admin_group=/services/litellm/admin

# make_admin_budget: creates the admin budget or corrects its fields, then reads it back.
make_admin_budget() {
  local desired path
  desired="$(PERIOD="$admin_period" yq --null-input --output-format json --indent 0 \
    '{"max_budget": null, "budget_duration": strenv(PERIOD)}')"
  read_budget "$admin_budget"
  differences "$desired" "$found"
  [ "$change_fields" != "{}" ] || return 0
  if [ "$found" = null ]; then path=/budget/new; else path=/budget/update; fi
  attempted+=("budget $admin_budget")
  ask "writing budget $admin_budget" "$path" "{\"budget_id\":\"$admin_budget\",${change_fields#\{}" discard
  read_budget "$admin_budget"
  differences "$desired" "$found"
  [ "$change_fields" = "{}" ] || fail "the budget $admin_budget did not read back as written"
}
# link_customer: puts the person's customer row, as read before the first write, on the admin budget, then reads it back.
link_customer() {
  plan_link "$admin_budget"
  [ -n "$link_path" ] || return 0
  attempted+=("customer row of $username")
  ask "writing the customer row of $username" "$link_path" "$(customer_body)" discard
  read_customer
  [ "$(yq '.budget_id' <<<"$customer_row")" = "$admin_budget" ] || fail "the customer row of $username did not read back on $admin_budget"
}

admin_command() {
  local person_groups
  username="${1-}"
  [ "$#" = 1 ] && [ -n "$username" ] || fail "usage: scripts/litellm_keys.sh admin <username>"
  connect
  sign_in_realm
  find_person "$username"
  fingerprint_of "$person_id"
  kcadm get "group-by-path$admin_group" --target-realm "$realm" --fields id --format csv --noquotes >/dev/null ||
    fail "$realm holds no $admin_group or Keycloak cannot be read"

  # The state this preflight enumerates is read before the first write, and each step is written and read back in this order, so a customer without a limit never stands without the marker.
  read_customer
  make_admin_budget
  ensure_member "$admin_group"
  person_groups="$(kcadm get "users/$person_id/groups" --target-realm "$realm" --fields path --format csv --noquotes)" ||
    fail "$unreadable"
  grep -qxF "$admin_group" <<<"$person_groups" || fail "$username did not read back in $admin_group"
  link_customer
  if [ "${#attempted[@]}" = 0 ]; then
    echo "litellm:admin: $username unchanged"
  else
    echo "litellm:admin: $username is in $admin_group on the budget $admin_budget; written: $(written_list)"
  fi
}

# LiteLLM's reset job runs every minute or so (litellm-config.yaml), so the task reads again every 10 seconds for 4 minutes.
reset_poll_seconds=10 reset_polls=24
# The port-forward outlives the waits, whose last read comes 4 minutes after the connection, with room for the reads.
reset_forward_limit=8m

# reset_agent_command <agent>: asks LiteLLM to reset the agent's own budget now, by its reset time alone, so that the job
# zeroes the spend of the customer rows on it and moves the budget's next reset to the first of the next month; reads the
# row until the budget's reset has moved past the instant it was asked for, which shows the job ran, and prints the spend
# read then: the budget is read before the customer row, so a moved reset means the row read after it is the one after the
# job; an agent answered again since the job has spend above 0, which is no failure.
reset_agent_command() {
  local agent="${1-}" index position=-1 sent spend_before spend reset_at
  username="$agent"
  [ "$#" = 1 ] && [ -n "$agent" ] || fail "usage: scripts/litellm_keys.sh reset-agent <agent>"
  forward_limit="$reset_forward_limit"
  connect
  sign_in_realm
  read_agents
  for index in "${!agent_ids[@]}"; do
    [ "${agent_ids[$index]}" != "$agent" ] || position=$index
  done
  [ "$position" -ge 0 ] || fail "no agent named $agent in /agents"
  fingerprint_of "${agent_subjects[$position]}"
  read_budget "$agent"
  [ "$found" != null ] || fail "$agent has no budget; run mise run litellm:keys"
  read_customer
  [ "$(yq '.budget_id' <<<"$customer_row")" = "$agent" ] ||
    fail "the customer row of $agent is not on its budget; run mise run litellm:keys"
  spend_before="$(yq '.spend' <<<"$customer_row")"
  echo "litellm:reset-agent: $agent spend $spend_before"
  sent="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  attempted+=("reset of budget $agent")
  ask "writing the reset of budget $agent" /budget/update "{\"budget_id\":\"$agent\",\"budget_reset_at\":\"$sent\"}" discard
  for _ in $(seq "$reset_polls"); do
    sleep "$reset_poll_seconds"
    read_budget "$agent"
    read_customer
    spend="$(yq '.spend' <<<"$customer_row")"
    reset_at="$(yq '.budget_reset_at' <<<"$found")"
    [[ $spend =~ ^[0-9.e+-]+$ && $reset_at =~ ^[0-9]{4}- ]] || continue
    if [ "$(date -u -d "$reset_at" +%s)" -gt "$(date -u -d "$sent" +%s)" ]; then
      echo "litellm:reset-agent: $agent spend $spend_before -> $spend; the budget resets next at $reset_at"
      return 0
    fi
  done
  fail "the reset of $agent did not move within $((reset_polls * reset_poll_seconds / 60)) minutes; LiteLLM's reset job may still run"
}

# scripts/litellm_cache_probe.sh sources this file for the connection and the requests, and runs none of the commands.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1-}" in
    keys)
      command_name=keys
      task_name=litellm:keys
      shift
      keys_command "$@"
      ;;
    key)
      command_name=key
      task_name=litellm:key
      shift
      key_command "$@"
      ;;
    admin)
      command_name="admin"
      task_name=litellm:admin
      shift
      admin_command "$@"
      ;;
    reset-agent)
      command_name=reset-agent
      task_name=litellm:reset-agent
      shift
      reset_agent_command "$@"
      ;;
    *) fail "usage: scripts/litellm_keys.sh keys [--plan] | key <app> [--replace] | admin <username> | reset-agent <agent>" ;;
  esac
fi
