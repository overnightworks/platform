#!/usr/bin/env bash
# Drive `mise run litellm:keys` and `mise run litellm:reset-agent` against a fake kubectl, kcadm and curl, for what a
# cluster cannot arrange cheaply: --plan lists, for each member of the realm group /agents, a budget named by the
# agent's client id with the table's agent_budget and period and the link of its customer row, and writes nothing; a run
# makes the budget with its amount only when none exists, so an amount set in LiteLLM's page stays and only a wrong
# period is corrected; it links the customer row, found under the fingerprint agent-runtime makes of the issuer and the
# service account's id, by /customer/new or by /customer/update of budget_id alone, so spend and alias stay; a second
# run writes nothing; a table without a number agent_budget, or a person among the members of /agents, is refused before
# any write; the reset task sends one POST
# /budget/update holding budget_id and budget_reset_at and nothing else, prints the agent's spend before and after,
# which is above 0 when a call came between the job and the read, waits at least 30 seconds between reads for at most 12
# minutes in all, leaves another agent's row as it was, and ends 1 without a write for a name that is no member of
# /agents or an agent whose budget or link is missing, and ends 1 naming what it wrote when the reset job does not run.
# Usage: mise exec -- tests/litellm/agent_budgets_follow_the_group_keep_spend_and_reset_by_budget.sh
# Proves docs/operations.md OPS-26.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_litellm.sh
source "$repository_root/tests/litellm/fake_litellm.sh"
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

# The cell adds to the shared fakes what it alone answers: the members of /agents, the shipped configuration and routes
# the commands read from the cluster, and the models and key rows of the app keys; the shipped files are its data.
cat >"$work_directory/answers" <<'FAKE'
answer() {
  case "$*" in
    *"get configmap litellm-keys"*) cat "$FAKE_LAYER/keys.yaml"; return ;;
    *"get deployment litellm "*) printf litellm-config; return ;;
    *"get configmap litellm-config"*) cat "$FAKE_LAYER/litellm-config.yaml"; return ;;
    *"get deployment litellm-front"*) printf front-routes; return ;;
    *"get configmap front-routes"*) cat "$FAKE_LAYER/front-route.yml"; return ;;
    *"get kustomization litellm"*) printf 'main@sha1:fake'; return ;;
  esac
  case "$kcadm_arguments" in
    "get group-by-path/agents "*) echo agents-group-id ;;
    "get groups/agents-group-id/members "*"--fields id,username --format csv --noquotes --offset "*)
      local offset="${kcadm_arguments##*--offset }"
      offset="${offset%% *}"
      sed -n "$((offset + 1)),$((offset + 100))p" "$FAKE_STATE/members" ;;
    *) return 1 ;;
  esac
}
FAKE
cat >"$work_directory/routes" <<'FAKE'
route() {
  case "$1" in
    /v1/models) reply='{"data":[{"id":"model-one"}]}' ;;
    "/key/list?key_alias="*)
      local alias="${1#*key_alias=}"
      alias="${alias%%&*}"
      local row="$FAKE_STATE/key-$alias.json"
      [ -f "$row" ] || echo "{\"key_alias\":\"$alias\",\"token\":\"hash-$alias\",\"max_budget\":1,\"budget_duration\":\"1d\",\"max_parallel_requests\":1,\"models\":[],\"allowed_routes\":[]}" >"$row"
      reply="{\"keys\":[$(cat "$row")]}" ;;
    /key/update)
      read_write_body
      local id
      id="$(yq --input-format json '.key' <<<"$data")"
      json -i ". * $data | del(.key) | .metadata.enable_prompt_caching = .enable_prompt_caching | del(.enable_prompt_caching)" "$FAKE_STATE/key-${id#hash-}.json" ;;
    *) return 1 ;;
  esac
}
FAKE
# The waits of the reset task are recorded and not slept; the forward's own short polls and the fake kubectl's wait are real.
cat >"$fake_bin/sleep" <<'FAKE'
#!/usr/bin/env bash
case "$1" in 0.*) exec "$FAKE_REAL_SLEEP" "$@" ;; esac
echo "$1" >>"$FAKE_STATE/sleeps"
FAKE
chmod +x "$fake_bin/sleep"
FAKE_REAL_SLEEP="$(command -v sleep)"
export FAKE_MASTER_KEY="$master_key" FAKE_ISSUER="$issuer" FAKE_REAL_SLEEP FAKE_NEXT_RESET="$next_reset" FAKE_JOB_TICKS=2 \
  FAKE_ANSWERS="$work_directory/answers" FAKE_ROUTES="$work_directory/routes"
install_fake_litellm "$fake_bin"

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
  fresh_fake_state "$1"
  : >"$FAKE_STATE/sleeps"
  for index in "${!agents[@]}"; do echo "${subjects[$index]},service-account-${agents[$index]}" >>"$FAKE_STATE/members"; done
}
# put_customer <agent index> <spend> <budget id>: a row as an earlier run or a hand left it.
put_customer() {
  printf '{"user_id":"%s","spend":%s,"alias":"keep","budget_id":"%s"}\n' "${fingerprints[$1]}" "$2" "$3" \
    >"$FAKE_STATE/customers/${fingerprints[$1]}.json"
}
customer_field() { field "$FAKE_STATE/customers/${fingerprints[$1]}.json" "$2"; }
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

# A person among the members of /agents stops the run before any write, app keys included, and gets no agent budget.
seed person-member
echo "33333333-aaaa-bbbb-cccc-000000000003,alice" >>"$FAKE_STATE/members"
run_task 1 litellm:keys
grep -q 'a member of /agents is no service account$' <<<"$output" && [ -z "$writes" ] ||
  fail "person member: not refused before a write: $output $writes"
echo "a person among the members of /agents ends litellm:keys with nothing written"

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

# An agent answered again between the job and the read has spend above 0; the moved reset still shows the job ran, so the
# task ends 0 and prints the spend it read.
seed called-after-job
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
FAKE_SPEND_AFTER_JOB=2 run_task 0 litellm:reset-agent agent-leonardo
grep -q "agent-leonardo spend 31.5 -> 2; the budget resets next at $next_reset\$" <<<"$output" ||
  fail "called after the job: the task does not report the spend it read once the reset moved: $output"
echo "a call between the job and the read does not fail the task, which prints the spend it read once the reset moved"

# A job that runs after the budget read and before the customer read is seen in the customer row read after it: the task
# reads the budget first, so the spend it prints is the one after the job.
seed job-on-budget
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
FAKE_JOB_ON=budget run_task 0 litellm:reset-agent agent-leonardo
grep -q "agent-leonardo spend 31.5 -> 0; the budget resets next at $next_reset\$" <<<"$output" ||
  fail "job on the budget read: the task does not print the spend after the job: $output"
polls_without_read_again="$(wc -l <"$FAKE_STATE/sleeps")"
echo "a job between the budget read and the customer read does not leave the pre-job spend in the output"

# A spend not below the one before, read once the reset moved, is read once more after one more wait, and the task prints
# the spend of that read; it does so on the last poll as well, which then does not end the task as if the reset never moved.
seed read-again
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
FAKE_JOB_ON=budget FAKE_SPEND_AFTER_JOB=31.5 run_task 0 litellm:reset-agent agent-leonardo
grep -q "agent-leonardo spend 31.5 -> 31.5; the budget resets next at $next_reset\$" <<<"$output" &&
  [ "$(wc -l <"$FAKE_STATE/sleeps")" = "$((polls_without_read_again + 1))" ] ||
  fail "read again: not one more wait and the spend of the second read: $(tr '\n' ' ' <"$FAKE_STATE/sleeps") $output"
seed read-again-last-poll
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
FAKE_JOB_ON=budget FAKE_JOB_TICKS=24 FAKE_SPEND_AFTER_JOB=31.5 run_task 0 litellm:reset-agent agent-leonardo
grep -q "agent-leonardo spend 31.5 -> 31.5; the budget resets next at $next_reset\$" <<<"$output" ||
  fail "read again on the last poll: the task does not print the spend it read: $output"
echo "a spend not below the one before is read once more, also on the last poll, and the task prints the spend it read"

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
