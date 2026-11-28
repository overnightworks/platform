#!/usr/bin/env bash
# Drive `mise run litellm:keys` and `mise run litellm:reset-agent` against a fake kubectl, kcadm and curl, for what a
# cluster cannot arrange cheaply: --plan lists, for each member of the realm group /agents, a budget named by the agent's
# client id with the table's agent_budget and period and the link of its customer row, and writes nothing; a run makes the
# budget with its amount only when none exists, so an amount set in LiteLLM's page stays and only a wrong period is
# corrected; it links the customer row, found under the fingerprint agent-runtime makes of the issuer and the service
# account's id, by /customer/new or by /customer/update of budget_id alone, so spend and alias stay; a second run writes
# nothing; a table without a number agent_budget is refused before any write; the reset task sends one POST /budget/update
# holding budget_id and budget_reset_at and nothing else, prints the agent's spend before and after, waits at least 30
# seconds between reads for at most 12 minutes in all, leaves another agent's row as it was, and ends 1 without a write
# for a name that is no member of /agents or an agent whose budget or link is missing, and ends 1 naming what it wrote
# when the reset job does not run.
# Usage: mise exec -- tests/litellm/agent_budgets_follow_the_group_keep_spend_and_reset_by_budget.sh
# Proves docs/operations.md OPS-26.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
layer="$repository_root/infrastructure/litellm"
master_key=sk-fake-master-key-0001
issuer=https://fake.example/realms/hallucinai
person_budget_id="$(yq '.litellm_settings.max_end_user_budget_id' "$layer/litellm-config.yaml")"
agent_budget="$(yq '.agent_budget' "$layer/keys.yaml")"
period="$(yq '.period' "$layer/keys.yaml")"
next_reset=2099-01-01T00:00:00Z
agents=(agent-leonardo agent-mozart)
subjects=(11111111-aaaa-bbbb-cccc-000000000001 22222222-aaaa-bbbb-cccc-000000000002)

# The fake answers what the commands read from the cluster and from Keycloak's kcadm; the shipped configuration and routes
# are its data. Each key row of the table starts with fields that differ from it.
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
arguments=("$@")
case " ${arguments[*]} " in
  *" sk-"*) echo "fake kubectl: a key in the arguments" >&2; exit 1 ;;
  *" rm -f -- "*) exit 0 ;;
  *" bash -c "*"config credentials"*) exit 0 ;;
  *"get secret litellm "*) printf '%s' "$FAKE_MASTER_KEY" | base64 --wrap=0; exit 0 ;;
  *"get service litellm "*) printf 4000; exit 0 ;;
  *port-forward*) echo "Forwarding from 127.0.0.1:4000 -> 4000"; exec "$FAKE_REAL_SLEEP" 600 ;;
  *"get configmap litellm-keys"*) cat "$FAKE_LAYER/keys.yaml"; exit 0 ;;
  *"get deployment litellm "*) printf litellm-config; exit 0 ;;
  *"get configmap litellm-config"*) cat "$FAKE_LAYER/litellm-config.yaml"; exit 0 ;;
  *"get deployment litellm-front"*) printf front-routes; exit 0 ;;
  *"get configmap front-routes"*) cat "$FAKE_LAYER/front-route.yml"; exit 0 ;;
  *"get kustomization litellm"*) printf 'main@sha1:fake'; exit 0 ;;
esac
for index in "${!arguments[@]}"; do
  [ "${arguments[$index]}" = /opt/keycloak/bin/kcadm.sh ] && break
done
kcadm_arguments="${arguments[*]:$((index + 1)):$((${#arguments[@]} - index - 3))}"
case "$kcadm_arguments" in
  "get group-by-path/agents "*) echo agents-group-id ;;
  "get groups/agents-group-id/members "*"--fields id,username --format csv --noquotes --offset "*)
    offset="${kcadm_arguments##*--offset }"
    offset="${offset%% *}"
    sed -n "$((offset + 1)),$((offset + 100))p" "$FAKE_STATE/members" ;;
  *) echo "fake kubectl: unexpected $kcadm_arguments" >&2; exit 1 ;;
esac
FAKE
# The fake LiteLLM keeps the budgets (a JSON list) and the customer rows (a file each) in FAKE_STATE, and records each
# write as its path and body. A POST /budget/update that sets budget_reset_at arms LiteLLM's reset job: from the
# FAKE_JOB_TICKS-th read of a customer row after it, the job zeroes the spend of the rows on that budget and moves the
# budget's reset to FAKE_NEXT_RESET; FAKE_JOB_TICKS=never leaves it unrun.
cat >"$fake_bin/curl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
url="${*: -1}"
path="${url#http://127.0.0.1:4000}"
config="$(cat)"
json() { yq --input-format json --output-format json --indent 0 "$@"; }
case "$path" in
  /realms/*/.well-known/openid-configuration) printf '{"issuer":"%s"}\n' "$FAKE_ISSUER"; exit 0 ;;
esac
for argument in "$@"; do
  case "$argument" in *"$FAKE_MASTER_KEY"*) echo "fake curl: the key in the arguments" >&2; exit 1 ;; esac
done
case "$config" in *"Bearer $FAKE_MASTER_KEY"*) ;; *) echo "fake curl: no master key on stdin" >&2; exit 1 ;; esac
budgets="$FAKE_STATE/budgets.json"
status=200 reply='{}'
case "$path" in
  /v1/models) reply='{"data":[{"id":"model-one"}]}' ;;
  /budget/list) reply="$(cat "$budgets")" ;;
  "/customer/info?end_user_id="*)
    row="$FAKE_STATE/customers/${path#*end_user_id=}.json"
    if [ ! -f "$row" ]; then status=404 reply=''; else
      if [ -f "$FAKE_STATE/armed" ] && [ "$FAKE_JOB_TICKS" != never ]; then
        echo read >>"$FAKE_STATE/armed"
        if [ "$(wc -l <"$FAKE_STATE/armed")" -gt "$FAKE_JOB_TICKS" ]; then
          armed_budget="$(head -n 1 "$FAKE_STATE/armed")"
          for customer in "$FAKE_STATE"/customers/*.json; do
            [ "$(yq --input-format json '.budget_id' "$customer")" != "$armed_budget" ] || json -i '.spend = 0' "$customer"
          done
          json -i "(.[] | select(.budget_id == \"$armed_budget\") | .budget_reset_at) = \"$FAKE_NEXT_RESET\"" "$budgets"
          rm "$FAKE_STATE/armed"
        fi
      fi
      reply="$(cat "$row")"
    fi ;;
  "/key/list?key_alias="*)
    alias="${path#*key_alias=}"
    alias="${alias%%&*}"
    row="$FAKE_STATE/key-$alias.json"
    [ -f "$row" ] || echo "{\"key_alias\":\"$alias\",\"token\":\"hash-$alias\",\"max_budget\":1,\"budget_duration\":\"1d\",\"max_parallel_requests\":1,\"models\":[],\"allowed_routes\":[]}" >"$row"
    reply="{\"keys\":[$(cat "$row")]}" ;;
  /budget/new | /budget/update | /customer/new | /customer/update | /key/update)
    data="$(grep '^data = ' <<<"$config")"
    data="${data#data = \"}"
    data="$(sed 's/\\"/"/g; s/\\\\/\\/g' <<<"${data%\"}")"
    echo "$path $data" >>"$FAKE_STATE/writes"
    id="$(yq --input-format json '.user_id // .budget_id // .key' <<<"$data")"
    case "$path" in
      /budget/new) json -i ". + [$data]" "$budgets" ;;
      /budget/update)
        json -i "(.[] | select(.budget_id == \"$id\")) *= $data" "$budgets"
        ! grep -q budget_reset_at <<<"$data" || echo "$id" >"$FAKE_STATE/armed" ;;
      /customer/new) echo '{"spend":0,"alias":null}' | json ". + $data" >"$FAKE_STATE/customers/$id.json" ;;
      /customer/update) json -i ". + $data" "$FAKE_STATE/customers/$id.json" ;;
      /key/update)
        row="$FAKE_STATE/key-${id#hash-}.json"
        json -i ". * $data | del(.key) | .metadata.enable_prompt_caching = .enable_prompt_caching | del(.enable_prompt_caching)" "$row" ;;
    esac ;;
  *) echo "fake curl: unexpected $path" >&2; exit 1 ;;
esac
case " $* " in *" --output /dev/null "*) reply="" ;; esac
printf '%s\n%s' "$reply" "$status"
FAKE
# The waits of the reset task are recorded and not slept; the forward's own short polls and the fake kubectl's wait are real.
cat >"$fake_bin/sleep" <<'FAKE'
#!/usr/bin/env bash
case "$1" in 0.*) exec "$FAKE_REAL_SLEEP" "$@" ;; esac
echo "$1" >>"$FAKE_STATE/sleeps"
FAKE
chmod +x "$fake_bin/kubectl" "$fake_bin/curl" "$fake_bin/sleep"
FAKE_REAL_SLEEP="$(command -v sleep)"
# mise puts its own kubectl before PATH and the tasks fall back to the PC's kubeconfig, so neither may be reachable.
export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,flux,flux2 KUBECONFIG=/nonexistent
[ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"
[ "$(command -v curl)" = "$fake_bin/curl" ] || fail "curl on PATH is not the fake"
export FAKE_MASTER_KEY="$master_key" FAKE_ISSUER="$issuer" FAKE_REAL_SLEEP FAKE_NEXT_RESET="$next_reset" FAKE_JOB_TICKS=2

# fingerprint_of <subject>: agent-runtime's recipe, computed here apart from the command.
fingerprint_of() {
  ISS="$issuer" SUB="$1" python3 -I -c '
import hashlib, json, os
identity = json.dumps([os.environ["ISS"], os.environ["SUB"]], ensure_ascii=False, separators=(",", ":"))
print("fp-" + hashlib.sha256(identity.encode("utf-8")).hexdigest())'
}
fingerprints=()
for subject in "${subjects[@]}"; do fingerprints+=("$(fingerprint_of "$subject")"); done

# use_table [<yq expression>]: the layer's files with the table reduced to one row and then edited, which the fake serves.
use_table() {
  rm -rf "$work_directory/layer"
  cp -r "$layer" "$work_directory/layer"
  yq -i '.apps = {"test-a": {"budget": 10, "parallel": 5}}' "$work_directory/layer/keys.yaml"
  [ -z "${1-}" ] || yq -i "$1" "$work_directory/layer/keys.yaml"
  export FAKE_LAYER="$work_directory/layer"
}
use_table

# seed <case name>: a fresh fake LiteLLM with no budget and no customer row, and the two agents as members of /agents.
seed() {
  export FAKE_STATE="$work_directory/state-$1"
  rm -rf "$FAKE_STATE"
  mkdir -p "$FAKE_STATE/customers"
  : >"$FAKE_STATE/writes"
  : >"$FAKE_STATE/sleeps"
  echo '[]' >"$FAKE_STATE/budgets.json"
  for index in "${!agents[@]}"; do echo "${subjects[$index]},service-account-${agents[$index]}" >>"$FAKE_STATE/members"; done
}
# put_budget <id> <max budget> <period>, put_customer <agent index> <spend> <budget id>: rows as an earlier run or a hand
# left them.
put_budget() {
  yq -i --input-format json --output-format json --indent 0 ". + [{\"budget_id\":\"$1\",\"max_budget\":$2,\"budget_duration\":\"$3\"}]" "$FAKE_STATE/budgets.json"
}
put_customer() {
  printf '{"user_id":"%s","spend":%s,"alias":"keep","budget_id":"%s"}\n' "${fingerprints[$1]}" "$2" "$3" \
    >"$FAKE_STATE/customers/${fingerprints[$1]}.json"
}
# field <JSON file> <yq expression>: a value of a row the fake keeps.
field() { yq --input-format json "$2" "$1"; }
customer_field() { field "$FAKE_STATE/customers/${fingerprints[$1]}.json" "$2"; }
budget_field() { field "$FAKE_STATE/budgets.json" ".[] | select(.budget_id == \"$1\") | $2"; }
# body_of <write path> <agent>: the body of the one write to the path that names the agent, as a sorted JSON list of its fields.
body_of() {
  grep "^$1 " "$FAKE_STATE/writes" | grep -F "$2" | head -n 1 | cut -d ' ' -f 2- |
    yq --input-format json --output-format json --indent 0 'keys | sort'
}

# run_task <expected exit> <task argument>...: runs the task, which must end as expected; sets status, output and writes.
# No output holds the master key, a fingerprint or a Keycloak id.
run_task() {
  local expected="$1" secret
  shift
  : >"$FAKE_STATE/writes"
  status=0
  output="$(cd "$repository_root" && mise run "$@" 2>&1)" || status=$?
  writes="$(cat "$FAKE_STATE/writes")"
  for secret in "$master_key" "${fingerprints[@]}" "${subjects[@]}"; do
    case "$output" in *"$secret"*) fail "$*: the output holds a key, a fingerprint or an id" ;; esac
  done
  [ "$status" = "$expected" ] || fail "$*: exit $status, not $expected: $output"
}

# The plan lists each agent's budget and link, exits 2 and writes nothing.
seed plan
run_task 2 litellm:keys --plan
for agent in "${agents[@]}"; do
  grep -q "^litellm:keys: budget $agent max_budget null -> $agent_budget\$" <<<"$output" &&
    grep -q "^litellm:keys: budget $agent budget_duration null -> $period\$" <<<"$output" &&
    grep -q "^litellm:keys: customer $agent budget_id null -> $agent\$" <<<"$output" ||
    fail "plan: the budget and the link of $agent are not listed: $output"
done
[ -z "$writes" ] || fail "plan: a write was sent: $writes"
echo "--plan lists each agent's budget with the table's amount and period and the link of its row, and writes nothing"

# A run makes each budget under the agent's client id with the amount and period, and a customer row under the fingerprint
# on it; a second run writes nothing.
seed create
run_task 0 litellm:keys
for index in "${!agents[@]}"; do
  agent="${agents[$index]}"
  [ "$(budget_field "$agent" .max_budget)" = "$agent_budget" ] && [ "$(budget_field "$agent" .budget_duration)" = "$period" ] ||
    fail "create: the budget $agent is not $agent_budget per $period"
  [ "$(customer_field "$index" .budget_id)" = "$agent" ] && [ "$(customer_field "$index" .user_id)" = "${fingerprints[$index]}" ] ||
    fail "create: the customer row of $agent is not under the fingerprint on its budget"
  [ "$(body_of /budget/new "\"budget_id\":\"$agent\"")" = '["budget_duration","budget_id","max_budget"]' ] ||
    fail "create: the budget $agent was made with other fields than its id, amount and period"
done
[ "$(budget_field "$person_budget_id" .max_budget)" != "$agent_budget" ] || fail "create: the person budget took the agents' amount"
run_task 0 litellm:keys
grep -q ' 0 changes made$' <<<"$output" && ! grep -q '/customer\|/budget/.* agent-' <<<"$writes" ||
  fail "create: a second run wrote or did not print 0 changes: $output $writes"
echo "a run makes one budget per member of /agents under its client id and a row under the fingerprint on it, and a second run writes nothing"

# An agent whose budget a hand made and whose row sits on the person budget with spend keeps its amount and its spend;
# another budget with a wrong period gets the period alone.
seed adopt
put_budget agent-leonardo 45 "$period"
put_customer 0 10 "$person_budget_id"
put_budget agent-mozart 12 1d
run_task 0 litellm:keys
[ "$(budget_field agent-leonardo .max_budget)" = 45 ] && [ "$(budget_field agent-mozart .max_budget)" = 12 ] ||
  fail "adopt: an amount set outside the table was written over"
[ "$(budget_field agent-mozart .budget_duration)" = "$period" ] || fail "adopt: the wrong period of agent-mozart's budget was not corrected"
[ "$(body_of /budget/update agent-mozart)" = '["budget_duration","budget_id"]' ] ||
  fail "adopt: the correction of agent-mozart's budget sent more than the id and the period: $writes"
! grep -q '^/budget/update .*agent-leonardo' <<<"$writes" || fail "adopt: the adopted budget was written: $writes"
[ "$(customer_field 0 .budget_id)" = agent-leonardo ] && [ "$(customer_field 0 .spend)" = 10 ] && [ "$(customer_field 0 .alias)" = keep ] ||
  fail "adopt: the link did not keep the row's spend and alias"
[ "$(body_of /customer/update "${fingerprints[0]}")" = '["budget_id","user_id"]' ] ||
  fail "adopt: the link sent more than the fingerprint and the budget"
echo "an adopted budget keeps its amount, a wrong period is corrected alone, and a link changes the budget alone with spend and alias kept"

# A table whose agent_budget is no number is refused before any write.
for edit in 'del(.agent_budget)' '.agent_budget = "thirty"'; do
  seed bad-table
  use_table "$edit"
  run_task 1 litellm:keys
  grep -q "the table's agent_budget is no number" <<<"$output" && [ -z "$writes" ] ||
    fail "bad table '$edit': not refused before a write: $output $writes"
done
use_table
echo "a table without a number agent_budget is refused naming it, before any write"

# The reset task: the budget and the reset time alone, spend before and after, waits of 30 seconds or more within 12
# minutes, another agent's row untouched.
seed reset
put_budget agent-leonardo "$agent_budget" "$period"
put_budget agent-mozart "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
put_customer 1 7 agent-mozart
run_task 0 litellm:reset-agent agent-leonardo
[ "$(grep -c . <<<"$writes")" = 1 ] && [ "$(body_of /budget/update agent-leonardo)" = '["budget_id","budget_reset_at"]' ] ||
  fail "reset: not one budget update of budget_id and budget_reset_at alone: $writes"
[[ $writes =~ \"budget_reset_at\":\"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\" ]] || fail "reset: budget_reset_at is no UTC instant: $writes"
grep -q 'agent-leonardo spend 31.5' <<<"$output" && grep -q 'agent-leonardo spend 31.5 -> 0' <<<"$output" ||
  fail "reset: the output does not give the spend before and after: $output"
[ "$(customer_field 0 .spend)" = 0 ] && [ "$(customer_field 1 .spend)" = 7 ] || fail "reset: leonardo is not at 0 or mozart's spend changed"
[ "$(customer_field 0 .budget_id)" = agent-leonardo ] && [ "$(budget_field agent-leonardo .max_budget)" = "$agent_budget" ] ||
  fail "reset: the link or the amount changed"
grep -q "$next_reset" <<<"$output" || fail "reset: the output does not name the budget's next reset: $output"
[ "$(wc -l <"$FAKE_STATE/sleeps")" -gt 0 ] && ! awk '$1 < 30 { bad = 1 } END { exit !bad }' "$FAKE_STATE/sleeps" ||
  fail "reset: it read again after less than 30 seconds: $(tr '\n' ' ' <"$FAKE_STATE/sleeps")"
echo "the reset task sends budget_id and budget_reset_at alone, prints the spend before and after and leaves another agent's row as it was"

# A job that never runs ends the task after 12 minutes of waits, naming the write it sent.
seed no-job
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
FAKE_JOB_TICKS=never run_task 1 litellm:reset-agent agent-leonardo
[ "$(awk '{ total += $1 } END { print total }' "$FAKE_STATE/sleeps")" = 720 ] ||
  fail "no job: the waits do not add up to 12 minutes: $(tr '\n' ' ' <"$FAKE_STATE/sleeps")"
grep -q '12 minutes' <<<"$output" && grep -q 'written or possibly written: reset of budget agent-leonardo' <<<"$output" ||
  fail "no job: the failure does not name the 12 minutes and the write: $output"
[ "$(customer_field 0 .spend)" = 31.5 ] || fail "no job: the task changed the spend itself"
echo "a reset job that does not run ends the task after 12 minutes, naming the write it sent, and the task never writes spend itself"

# A name that is no member of /agents, no name, an agent without a budget and one whose row is not on it are refused with nothing written.
seed refused
put_budget agent-mozart "$agent_budget" "$period"
put_customer 1 7 agent-mozart
run_task 1 litellm:reset-agent agent-nobody
grep -q 'no agent named agent-nobody in /agents; nothing changed$' <<<"$output" && [ -z "$writes" ] || fail "unknown: not refused with nothing written: $output $writes"
run_task 1 litellm:reset-agent
grep -q 'usage: scripts/litellm_keys.sh reset-agent <agent>' <<<"$output" && [ -z "$writes" ] || fail "no name: not refused as usage: $output $writes"
run_task 1 litellm:reset-agent agent-leonardo
grep -q 'agent-leonardo has no budget; run mise run litellm:keys; nothing changed$' <<<"$output" && [ -z "$writes" ] ||
  fail "no budget: not refused with nothing written: $output $writes"
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 "$person_budget_id"
run_task 1 litellm:reset-agent agent-leonardo
grep -q 'not on its budget; run mise run litellm:keys; nothing changed$' <<<"$output" && [ -z "$writes" ] ||
  fail "unlinked: not refused with nothing written: $output $writes"
[ "$(customer_field 0 .spend)" = 31.5 ] && [ "$(customer_field 1 .spend)" = 7 ] || fail "refused: a row changed"
echo "an unknown name, a missing name, an agent without a budget and one not on it are refused with nothing written"
