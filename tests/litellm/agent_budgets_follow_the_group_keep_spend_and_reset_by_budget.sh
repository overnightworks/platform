#!/usr/bin/env bash
# Spec: OPS-26, OPS-43, OPS-45.
# Drive `mise run litellm:keys` and `mise run litellm:reset-agent` against a fake kubectl, kcadm and curl, for what a
# cluster cannot arrange cheaply: --plan lists, for each member of the realm group /agents, a budget named by the
# agent's client id with the table's agent_budget and period and the link of its customer row, and writes nothing; a run
# makes the budget with its amount only when none exists, so an amount set in LiteLLM's page stays and only a wrong
# period is corrected; it links the customer row, found under the fingerprint agent-runtime makes of the issuer and the
# service account's id, by /customer/new or by /customer/update of budget_id alone, so spend and alias stay; a second
# run writes nothing; a table without a number agent_budget, or a person among the members of /agents, is refused before
# any write; the reset task sends one POST
# /budget/update holding budget_id and budget_reset_at and nothing else, prints the agent's spend before and after,
# which is above 0 when a call came between the job and the read, waits at least 10 seconds between reads for at most 4
# minutes in all, leaves another agent's row as it was, and ends 1 without a write for a name that is no member of
# /agents or an agent whose budget or link is missing, and ends 1 naming what it wrote when the reset job does not run;
# a TERM to mise run alone while it waits for the reset names the reset and leaves no process.
# Usage: mise exec -- tests/litellm/agent_budgets_follow_the_group_keep_spend_and_reset_by_budget.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_litellm.sh
source "$repository_root/tests/litellm/fake_litellm.sh"
# shellcheck source=own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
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
# With FAKE_SIGNAL_AT=wait the first wait of the task sends it FAKE_SIGNAL.
{
  echo '#!/usr/bin/env bash'
  declare -f interrupt_run
  cat <<'FAKE'
case "$1" in 0.*) exec "$FAKE_REAL_SLEEP" "$@" ;; esac
echo "$1" >>"$FAKE_STATE/sleeps"
[ "${FAKE_SIGNAL_AT-}" != wait ] || [ "$(wc -l <"$FAKE_STATE/sleeps")" != 1 ] || interrupt_run "$FAKE_SIGNAL"
FAKE
} >"$fake_bin/sleep"
chmod +x "$fake_bin/sleep"
# The limit each background port-forward is started under is recorded, then the real timeout runs.
cat >"$fake_bin/timeout" <<'FAKE'
#!/usr/bin/env bash
case "$*" in *"port-forward service/litellm"*) echo "$1" >>"$FAKE_STATE/forward_limits" ;; esac
exec "$FAKE_REAL_TIMEOUT" "$@"
FAKE
chmod +x "$fake_bin/timeout"
FAKE_REAL_SLEEP="$(command -v sleep)"
FAKE_REAL_TIMEOUT="$(command -v timeout)"
export FAKE_REAL_TIMEOUT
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
row_field() { field "$FAKE_STATE/key-$1.json" "$2"; }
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
# another budget with a wrong period gets the period alone; the person budget and the app key, which exist, keep their
# amounts too, and --plan lists each kept amount beside the table's, counts none of them as a change and ends 0.
person_budget="$(yq '.person_budget' "$layer/keys.yaml")"
seed adopt
put_budget "$person_budget_id" 99 "$period"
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
[ "$(budget_field "$person_budget_id" .max_budget)" = 99 ] || fail "adopt: the person budget's amount was written over"
[ "$(row_field test-a .max_budget)" = 1 ] || fail "adopt: the app key's amount was written over"
for kept in "budget agent-leonardo max_budget 45, keys.yaml $agent_budget" "budget agent-mozart max_budget 12, keys.yaml $agent_budget" \
  "budget $person_budget_id max_budget 99, keys.yaml $person_budget" "key test-a max_budget 1, keys.yaml 10"; do
  grep -q "^litellm:keys: kept $kept\$" <<<"$output" || fail "adopt: no line says '$kept': $output"
done
grep -q '^litellm:keys: 4 amounts differ from keys.yaml and stay$' <<<"$output" || fail "adopt: the kept amounts are not counted: $output"
run_task 0 litellm:keys --plan
grep -q ' 0 changes planned, nothing written$' <<<"$output" && grep -q '^litellm:keys: 4 amounts differ from keys.yaml and stay$' <<<"$output" ||
  fail "adopt: --plan counts a kept amount as a change or does not count them: $output"
echo "an adopted budget keeps its amount, a wrong period is corrected alone, a link changes the budget alone with spend and alias kept, and kept amounts are listed, counted and no change"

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

# The reset task: the budget and the reset time alone, spend before and after, waits of 10 seconds or more within 4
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
[ "$(wc -l <"$FAKE_STATE/sleeps")" -gt 0 ] && ! awk '$1 < 10 { bad = 1 } END { exit !bad }' "$FAKE_STATE/sleeps" ||
  fail "reset: it read again after less than 10 seconds: $(tr '\n' ' ' <"$FAKE_STATE/sleeps")"
echo "the reset task sends budget_id and budget_reset_at alone, prints the spend before and after and leaves another agent's row as it was"

# The task prints the spend it reads once the reset has moved. An agent answered again between the job and that read has
# spend above 0, which is no failure. A job that runs after the previous customer read and before the budget's reply is
# seen in the customer row read after the reply: the task reads the budget first, so it never prints the pre-job spend.
# Each case: id, FAKE_JOB_ON, the spend the job leaves, which the task prints.
for reset_case in called-after-job,customer,2 job-before-the-budget-reply,budget,0; do
  IFS=, read -r case_id job_on spend_after_job <<<"$reset_case"
  seed "$case_id"
  put_budget agent-leonardo "$agent_budget" "$period"
  put_customer 0 31.5 agent-leonardo
  FAKE_JOB_ON="$job_on" FAKE_SPEND_AFTER_JOB="$spend_after_job" run_task 0 litellm:reset-agent agent-leonardo
  grep -q "agent-leonardo spend 31.5 -> $spend_after_job; the budget resets next at $next_reset\$" <<<"$output" ||
    fail "$case_id: the task does not print the spend it read once the reset moved: $output"
done
echo "the task prints the spend it read once the reset moved: after a call between the job and the read, and after a job before the budget's reply"

# A job that never runs ends the task after 4 minutes of waits, naming the write it sent.
seed no-job
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
FAKE_JOB_TICKS=never run_task 1 litellm:reset-agent agent-leonardo
[ "$(awk '{ total += $1 } END { print total }' "$FAKE_STATE/sleeps")" = 240 ] ||
  fail "no job: the waits do not add up to 4 minutes: $(tr '\n' ' ' <"$FAKE_STATE/sleeps")"
grep -q '4 minutes' <<<"$output" && grep -q 'written or possibly written: reset of budget agent-leonardo' <<<"$output" ||
  fail "no job: the failure does not name the 4 minutes and the write: $output"
[ "$(customer_field 0 .spend)" = 31.5 ] || fail "no job: the task changed the spend itself"
forward_seconds="$(awk '{ print ($1 ~ /m$/ ? $1 * 60 : $1 + 0) }' "$FAKE_STATE/forward_limits")"
[ "$forward_seconds" -gt "$(awk '{ total += $1 } END { print total }' "$FAKE_STATE/sleeps")" ] ||
  fail "no job: the port-forward ends before the waits do: $(tr '\n' ' ' <"$FAKE_STATE/forward_limits")"
echo "a reset job that does not run ends the task after 4 minutes, naming the write it sent, and the task never writes spend itself"

# A TERM while the task waits for the reset names the write it sent, and the forward goes with the task.
seed signalled-wait
put_budget agent-leonardo "$agent_budget" "$period"
put_customer 0 31.5 agent-leonardo
(cd "$repository_root" && echo "$BASHPID" >"$FAKE_STATE/run" &&
  FAKE_JOB_TICKS=never FAKE_SIGNAL_AT=wait FAKE_SIGNAL=TERM exec "${in_own_session[@]}" mise run litellm:reset-agent agent-leonardo) \
  >"$work_directory/signal-output" 2>&1 &
run_pid=$!
wait_for_file "$FAKE_STATE/sleeps" "$run_pid" || fail "signalled wait: the task never waited: $(cat "$work_directory/signal-output")"
wait_for_session "$run_pid" || fail "signalled wait: a process of the task, its forward among them, outlived the signal"
status=0
wait "$run_pid" || status=$?
[ "$status" = 143 ] || fail "signalled wait: mise run ended $status, not 143: $(cat "$work_directory/signal-output")"
grep -q '^litellm:reset-agent: interrupted; written or possibly written: reset of budget agent-leonardo; run again to complete it$' \
  "$work_directory/signal-output" ||
  fail "signalled wait: the output does not name the reset: $(cat "$work_directory/signal-output")"
echo "a TERM to mise run alone while the task waits for the reset names it and leaves no forward"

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
