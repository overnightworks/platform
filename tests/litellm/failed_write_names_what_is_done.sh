#!/usr/bin/env bash
# Spec: OPS-14, OPS-16, OPS-43, OPS-44, OPS-45, OPS-46, OPS-48, OPS-49, OPS-50, OPS-51, OPS-52, OPS-53, OPS-54, OPS-55.
# Drive `mise run litellm:keys` and `mise run litellm:key` against a fake kubectl and a fake curl, for the outcomes the
# cluster cannot arrange: a write that fails midway stops the rest, names what was made, which one failed and what was
# not made, and prints no reply body, a lost answer included; a failed key registration names the step and the status;
# another value under the alias is refused without --replace and replaced with it by deleting that one key by its hash
# and registering the Secret's value; a failure between the delete and the registration says that the alias holds no key
# and the command without --replace makes it, a lost answer that it may hold the new one; a failed delete says the alias
# may hold no key, and a TERM to mise run alone or a read-back that differs after the registration says the alias may hold or was given the new key
# and names no command that completes it; a TERM to mise run alone after a write of litellm:keys says so and names --plan; a key keeps its live amount, which --plan lists beside the table's and counts
# as no change, and a new key carries the table's amount or the replaced key's; a change of one field sends no period; a
# row's prompt_caching reaches its key as enable_prompt_caching, true by default, and is read back from the key's metadata; a table that is no table of numbers
# or holds a prompt_caching that is no boolean, a revision that is absent or changes while the table is read and a value with a newline are refused before any write; and neither a key's value, the master
# key nor the value's sha256 reaches an argument or any output, tracing included, while the value does reach curl's stdin;
# the same holds for `mise run litellm:cache-probe`, which reads the spend log without a key filter and counts the rows
# of its key by the hash itself.
# Usage: mise exec -- tests/litellm/failed_write_names_what_is_done.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=../keycloak/fake_kcadm.sh
source "$repository_root/tests/keycloak/fake_kcadm.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
layer="$repository_root/infrastructure/litellm"
master_key=sk-fake-master-key-0001
app_key=sk-fake-app-value-0123456789
reply_body=REPLY-BODY-THAT-MUST-NOT-APPEAR

# The fake answers what the task reads from the cluster; the shipped table, configuration and routes are its data, and
# /agents has no member, so that no agent budget joins the writes counted here.
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
case " $* " in *" sk-"*) echo "fake kubectl: a key in the arguments" >&2; exit 1 ;; esac
case "$*" in
  *" rm -f -- "* | *" bash -c "*"config credentials"* | *"groups/agents-group-id/members "*) ;;
  *"get group-by-path/agents "*) echo agents-group-id ;;
  *"get secret litellm "*) printf '%s' "$FAKE_MASTER_KEY" | base64 --wrap=0 ;;
  *"get service litellm "*) printf 4000 ;;
  *port-forward*) echo "Forwarding from 127.0.0.1:4000 -> 4000"; exec sleep 600 ;;
  *"get configmap litellm-keys"*) cat "$FAKE_LAYER/keys.yaml" ;;
  *"get deployment litellm "*) printf litellm-config ;;
  *"get configmap litellm-config"*) cat "$FAKE_LAYER/litellm-config.yaml" ;;
  *"get deployment litellm-front"*) printf front-routes ;;
  *"get configmap front-routes"*) cat "$FAKE_LAYER/front-route.yml" ;;
  *"get kustomization litellm"*)
    reads="$(cat "$FAKE_STATE/revision-reads" 2>/dev/null || echo 0)"
    echo $((reads + 1)) >"$FAKE_STATE/revision-reads"
    case "$FAKE_REVISION" in
      absent) ;;
      changing) printf 'main@sha1:read-%s' "$reads" ;;
      *) printf 'main@sha1:fake' ;;
    esac ;;
  *"get secret hopin "*) printf '%s' "$FAKE_SECRET_VALUE" | base64 --wrap=0 ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1 ;;
esac
FAKE
# The fake LiteLLM lists one model and keeps what it is told in FAKE_STATE: the person budget, and for each app a key,
# which starts with fields that all differ from the table; hopin's starts absent, or held by another value when
# FAKE_HOPIN_HOLDER is set. A write named by FAKE_FAILING_WRITE (a path and a body marker) is answered with 500 and a
# body, or with FAKE_TRANSPORT_FAILURE after it was applied with a lost answer; every other write is applied and
# answered 200. It records each write's path, the body of the updates, registrations and deletions, and whether the key
# value reached its stdin, and keeps a stored key's enable_prompt_caching in its metadata as LiteLLM does. After it
# applied a registration, FAKE_GENERATE_DRIFT=field reads the row back with another
# limit and =token under another value. After it applied a write to the path FAKE_SIGNAL_AFTER, it sends a TERM to the
# mise run alone and answers once the task got it.
{
  echo '#!/usr/bin/env bash'
  declare -f interrupt_run
  cat <<'FAKE'
set -euo pipefail
url="${*: -1}"
path="${url#http://127.0.0.1:4000}"
config="$(cat)"
case "$path" in /realms/*) echo '{"issuer":"https://fake.example/realms/hallucinai"}'; exit 0 ;; esac
for argument in "$@"; do
  case "$argument" in *"$FAKE_MASTER_KEY"* | *"$FAKE_APP_KEY"* | *"$FAKE_APP_HASH"*) echo "fake curl: a key or its hash in the arguments" >&2; exit 1 ;; esac
done
case "$config" in *"Bearer $FAKE_MASTER_KEY"* | *"Bearer $FAKE_APP_KEY"*) ;; *) echo "fake curl: no key on stdin" >&2; exit 1 ;; esac
case "$config" in *"$FAKE_APP_KEY"*) echo "app-key-on-stdin $path" >>"$FAKE_STATE/writes" ;; esac
json() { yq --input-format json --output-format json --indent 0 "$@"; }
# keep_caching_in_metadata <row file>: moves the row's enable_prompt_caching into its metadata.
keep_caching_in_metadata() {
  json -i 'if has("enable_prompt_caching") then .metadata.enable_prompt_caching = .enable_prompt_caching | del(.enable_prompt_caching) else . end' "$1"
}
status=200 reply='{}'
case "$path" in
  /v1/models)
    reply='{"data":[{"id":"model-one"}]}'
    [ -z "$FAKE_PROBE" ] || reply='{"data":[{"id":"model-one"},{"id":"text/haiku"}]}' ;;
  # The probe's three rounds: the first writes the cache, each later one reads the prefix the round before left and extends it.
  /v1/chat/completions)
    echo round >>"$FAKE_STATE/rounds"
    case "$(wc -l <"$FAKE_STATE/rounds")" in
      1) usage='"cache_creation_input_tokens":2900,"cache_read_input_tokens":0' ;;
      2) usage='"cache_creation_input_tokens":100,"cache_read_input_tokens":2900' ;;
      *) usage='"cache_creation_input_tokens":100,"cache_read_input_tokens":3000' ;;
    esac
    reply="data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}"$'\n'"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":3000,\"completion_tokens\":2,$usage}}"$'\n'"data: [DONE]" ;;
  # The log of the probe's three calls under the app key's hash, and a third call of another key under the same person.
  /spend/logs)
    spend_row() {
      printf '{"api_key":"%s","end_user":"fp-litellm-cache-probe","startTime":"2099-01-01T00:00:00","metadata":{"additional_usage_values":{"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s}}}' "$1" "$2" "$3"
    }
    reply="[$(spend_row "$FAKE_APP_HASH" 2900 0),$(spend_row "$FAKE_APP_HASH" 100 2900),$(spend_row "$FAKE_APP_HASH" 100 3000),$(spend_row hash-another-key 0 7)"
    # Earlier runs of the probe person leave rows behind; many of them make the selected rows longer than a pipe holds.
    old_row="$(spend_row "$FAKE_APP_HASH" 0 0)"
    for _ in $(seq "${FAKE_OLD_ROWS:-0}"); do reply+=",${old_row/2099/2000}"; done
    reply+="]" ;;
  # A budget and a key made in the page sit beside what the script writes; the table names neither.
  /budget/list)
    reply='[{"budget_id":"page-made-budget","max_budget":77}]'
    [ ! -f "$FAKE_STATE/budget.json" ] || reply="[{\"budget_id\":\"page-made-budget\",\"max_budget\":77},$(cat "$FAKE_STATE/budget.json")]" ;;
  "/key/list?key_alias=hopin"*)
    row="$FAKE_STATE/row-hopin.json"
    [ -z "$FAKE_HOPIN_HOLDER" ] || [ -f "$row" ] || [ -f "$FAKE_STATE/hopin-deleted" ] ||
      printf '{"key_alias":"hopin","token":"hash-old-hopin","max_budget":1,"budget_duration":"1d","max_parallel_requests":1,"models":[],"allowed_routes":[]}' >"$row"
    reply='{"keys":[]}'
    [ ! -f "$row" ] || reply="{\"keys\":[$(cat "$row")]}" ;;
  "/key/list?key_alias="*)
    alias="${path#*key_alias=}"
    alias="${alias%%&*}"
    row="$FAKE_STATE/row-$alias.json"
    [ -f "$row" ] || printf '{"key_alias":"%s","token":"hash-%s","max_budget":1,"budget_duration":"1d","max_parallel_requests":1,"models":[],"allowed_routes":[]}' \
      "$alias" "$alias" >"$row"
    reply="{\"keys\":[$(cat "$row")]}" ;;
  /key/list*)
    reply='{"keys":[{"key_alias":"page-made-key","token":"hash-page-made-key","max_budget":5}]}' ;;
  *)
    echo "write $path" >>"$FAKE_STATE/writes"
    data="$(grep '^data = ' <<<"$config")"
    data="${data#data = \"}"
    data="$(sed 's/\\"/"/g; s/\\\\/\\/g' <<<"${data%\"}")"
    failing=false
    [ -z "$FAKE_FAILING_WRITE" ] || case "$path $config" in *"$FAKE_FAILING_WRITE"*) failing=true ;; esac
    if [ "$failing" = false ] || [ -n "$FAKE_TRANSPORT_FAILURE" ]; then
      case "$path" in
        /key/update)
          echo "update $data" >>"$FAKE_STATE/bodies"
          for row in "$FAKE_STATE"/row-*.json; do
            [ "$(yq --output-format yaml '.token' "$row")" != "$(yq --input-format json '.key' <<<"$data")" ] ||
              { json -i ". * $data" "$row"; keep_caching_in_metadata "$row"; }
          done ;;
        /key/generate)
          echo "register $data" >>"$FAKE_STATE/bodies"
          value="$(yq --input-format json '.key' <<<"$data")"
          token="$(printf '%s' "$value" | sha256sum)"
          row="$FAKE_STATE/row-$(yq --input-format json '.key_alias' <<<"$data").json"
          json "del(.key) | .token = \"${token%% *}\"" <<<"$data" >"$row"
          keep_caching_in_metadata "$row"
          case "$FAKE_GENERATE_DRIFT" in
            field) json -i '.max_parallel_requests += 1' "$row" ;;
            token) json -i '.token = "hash-another"' "$row" ;;
          esac ;;
        /key/delete)
          echo "delete $data" >>"$FAKE_STATE/bodies"
          for row in "$FAKE_STATE"/row-*.json; do
            [ "$(yq --output-format yaml '.token' "$row")" != "$(yq --input-format json '.keys[0]' <<<"$data")" ] || { rm "$row"; touch "$FAKE_STATE/hopin-deleted"; }
          done ;;
        /budget/new | /budget/update)
          echo "budget $data" >>"$FAKE_STATE/bodies"
          [ -f "$FAKE_STATE/budget.json" ] || echo '{}' >"$FAKE_STATE/budget.json"
          json -i ". * $data" "$FAKE_STATE/budget.json" ;;
      esac
    fi
    [ "$FAKE_SIGNAL_AFTER" != "$path" ] || interrupt_run TERM
    [ "$failing" = false ] || { [ -z "$FAKE_TRANSPORT_FAILURE" ] || exit 28; status=500 reply="$FAKE_REPLY_BODY"; } ;;
esac
case " $* " in *" --output /dev/null "*) reply="" ;; esac
printf '%s\n%s' "$reply" "$status"
FAKE
} >"$fake_bin/curl"
chmod +x "$fake_bin/kubectl" "$fake_bin/curl"
# mise puts its own kubectl before PATH and the tasks fall back to the PC's kubeconfig, so neither may be reachable.
export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,flux,flux2 KUBECONFIG=/nonexistent
[ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"
[ "$(command -v curl)" = "$fake_bin/curl" ] || fail "curl on PATH is not the fake"
export FAKE_MASTER_KEY="$master_key" FAKE_APP_KEY="$app_key" FAKE_SECRET_VALUE="$app_key" FAKE_REPLY_BODY="$reply_body"
FAKE_APP_HASH="$(printf '%s' "$app_key" | sha256sum)"
export FAKE_APP_HASH="${FAKE_APP_HASH%% *}" FAKE_PROBE=""
export FAKE_REVISION=applied FAKE_TRANSPORT_FAILURE="" FAKE_HOPIN_HOLDER="" FAKE_GENERATE_DRIFT="" FAKE_SIGNAL_AFTER=""

budget_id="$(yq '.litellm_settings.max_end_user_budget_id' "$layer/litellm-config.yaml")"
# use_table [<yq expression>]: the layer's files with the table reduced to the test's own rows and then edited, which the
# fake serves from now on. The rows sort as hopin, test-a, test-b, and hopin is the one without a key.
use_table() {
  rm -rf "$work_directory/layer"
  cp -r "$layer" "$work_directory/layer"
  yq -i '.apps = {"hopin": {"budget": 10, "parallel": 5}, "test-a": {"budget": 10, "parallel": 5}, "test-b": {"budget": 10, "parallel": 5}}' \
    "$work_directory/layer/keys.yaml"
  [ -z "${1-}" ] || yq -i "$1" "$work_directory/layer/keys.yaml"
  export FAKE_LAYER="$work_directory/layer"
}
use_table

runner=(mise run)
# run_task <case name> <expected exit> <failing write marker> <task argument>...: runs the task, which must end as
# expected, and sets status, output and writes; a case name used again keeps its fake LiteLLM's state.
run_task() {
  local case_name="$1" expected="$2" secret
  export FAKE_FAILING_WRITE="$3" FAKE_STATE="$work_directory/state-$1"
  shift 3
  mkdir -p "$FAKE_STATE"
  : >"$FAKE_STATE/writes"
  : >"$FAKE_STATE/bodies"
  rm -f "$FAKE_STATE/revision-reads"
  status=0
  output="$(cd "$repository_root" && "${runner[@]}" "$@" 2>&1)" || status=$?
  writes="$(cat "$FAKE_STATE/writes")"
  # A value the task must never print: the keys, and the sha256 of the app key.
  value_hash="$(printf '%s' "$app_key" | sha256sum)"
  for secret in "$master_key" "$app_key" "$reply_body" "${value_hash%% *}"; do
    case "$output" in *"$secret"*) fail "$case_name: the output holds a value or a reply body" ;; esac
  done
  [ "$status" = "$expected" ] || fail "$case_name: exit $status, not $expected: $output"
}

run_task failed-midway 1 /key/update litellm:keys
grep -q "writing key test-a answered with status 500, not 200; made: budget:$budget_id; failed: key:test-a; not made: key:test-b\$" \
  <<<"$output" || fail "failed-midway: the output does not name what was made, what failed and what was not: $output"
grep -q '^litellm:keys: table of revision main@sha1:fake$' <<<"$output" || fail "failed-midway: no revision: $output"
[ "$(grep -c '^write ' <<<"$writes")" = 2 ] ||
  fail "failed-midway: a write ran after the failed one, or the made ones did not run: $writes"
echo "a write that fails midway stops the rest and names what was made, which one failed and what was not, with no reply body"

FAKE_TRANSPORT_FAILURE=1 run_task lost-answer 1 hash-test-a litellm:keys
grep -q "writing key test-a answered with status 000, not 200; made: budget:$budget_id; failed: key:test-a; not made: key:test-b\$" \
  <<<"$output" || fail "lost-answer: the write that may have happened is not named as failed: $output"
FAKE_TRANSPORT_FAILURE=1 run_task lost-last-answer 1 hash-test-b litellm:keys
grep -q 'failed: key:test-b; not made: none$' <<<"$output" ||
  fail "lost-last-answer: the last write is not named as failed with nothing left: $output"
echo "a write whose answer is lost is named as failed, apart from the ones never tried"

run_task failed-registration 1 /key/generate litellm:key hopin
grep -q 'making the key of hopin answered with status 500, not 200' <<<"$output" ||
  fail "failed-registration: the output does not name the step and the status: $output"
grep -q '^litellm:key: table of revision main@sha1:fake$' <<<"$output" || fail "failed-registration: no revision: $output"
[ "$writes" = $'app-key-on-stdin /key/generate\nwrite /key/generate' ] ||
  fail "failed-registration: the value did not reach curl's stdin in one write: $writes"
echo "a failed registration names its step and status, and the value reaches only curl's stdin"

runner=(bash -x "$repository_root/scripts/litellm_keys.sh")
run_task traced-registration 1 /key/generate key hopin
[ "$writes" = $'app-key-on-stdin /key/generate\nwrite /key/generate' ] ||
  fail "traced-registration: the value did not reach curl's stdin in one write: $writes"
runner=(mise run)
echo "a script run under bash -x prints no value"

# A value that is not one printable line is refused before any write, a trailing newline included.
for value in $'sk-fake-app-value-0123456789\n' $'sk-fake-app-value\n0123456789' $'sk-fake-app-value-0123456789\n\n'; do
  FAKE_SECRET_VALUE="$value" run_task newline-value 1 "" litellm:key hopin
  grep -q 'is not one printable line starting with sk-' <<<"$output" || fail "newline-value: the value was not refused as such: $output"
  [ -z "$writes" ] || fail "newline-value: a write ran: $writes"
done
echo "a value with a newline, a trailing one included, is refused before any write"

# A table that is no table of numbers is refused, naming the row, before any write.
table_cases=(
  'no-person-budget~del(.person_budget)~the table.s person_budget is no number'
  'budget-typo~del(.apps.hopin.budget) | .apps.hopin.buget = 12~row hopin has no number budget'
  'budget-text~.apps.hopin.budget = "ten"~row hopin has no number budget'
  'parallel-missing~del(.apps.hopin.parallel)~row hopin has no whole number parallel'
  'caching-text~.apps.hopin.prompt_caching = "no"~row hopin has no boolean prompt_caching'
  'caching-null~.apps.hopin.prompt_caching = null~row hopin has no boolean prompt_caching'
  'row-scalar~.apps.hopin = 5~row hopin is no map'
  'apps-null~.apps = null~apps are no map with a row'
  'apps-number~.apps = 5~apps are no map with a row'
  'apps-empty~.apps = {}~apps are no map with a row'
  'bad-name~.apps.Bad_Name = .apps.hopin~which is no namespace name'
)
for table_case in "${table_cases[@]}"; do
  IFS='~' read -r case_name edit expected <<<"$table_case"
  for task in "litellm:keys" "litellm:key hopin"; do
    use_table "$edit"
    run_task "$case_name" 1 "" $task
    grep -q "$expected" <<<"$output" || fail "$case_name: $task did not refuse the table as '$expected': $output"
    [ -z "$writes" ] || fail "$case_name: $task wrote: $writes"
  done
done
use_table
echo "a table without a number for the person budget or a row's limits, or without rows, is refused naming the row, with no write"

for revision in absent changing; do
  FAKE_REVISION="$revision" run_task "revision-$revision" 1 "" litellm:keys
  grep -q 'litellm has applied no revision\|applied another revision while the table was read' <<<"$output" ||
    fail "revision-$revision: the revision was not refused as such: $output"
  [ -z "$writes" ] || fail "revision-$revision: a write ran: $writes"
done
echo "an absent revision, or one that changes while the table is read, is refused before any write"

# A key's live amount (1, where the table says 10) is kept: a run writes every other field, a second plan lists the amount
# beside the table's, counts it and ends 0, and a changed table amount writes nothing.
use_table 'del(.apps.hopin)'
run_task kept-amount 0 "" litellm:keys
! grep -q '^update .*"max_budget"' "$FAKE_STATE/bodies" || fail "kept-amount: an update holds the table's amount: $(cat "$FAKE_STATE/bodies")"
run_task kept-amount 0 "" litellm:keys --plan
grep -q ' 0 changes planned' <<<"$output" || fail "kept-amount: a second plan differs: $output"
grep -q '^litellm:keys: kept key test-a max_budget 1, keys.yaml 10$' <<<"$output" &&
  grep -q '^litellm:keys: 2 amounts differ from keys.yaml and stay$' <<<"$output" ||
  fail "kept-amount: the plan does not list and count the live amounts: $output"
! grep -q 'page-made' <<<"$output" || fail "kept-amount: the plan names a budget or key made in the page: $output"
use_table 'del(.apps.hopin) | .apps."test-a".budget += 1'
run_task kept-amount 0 "" litellm:keys
grep -q '^litellm:keys: kept key test-a max_budget 1, keys.yaml 11$' <<<"$output" && grep -q ' 0 changes made$' <<<"$output" ||
  fail "kept-amount: a changed table amount was written or not listed: $output"
use_table
echo "a key's live amount stays, is listed beside the table's amount and counted, and is no change"

# A change of one field, on the settled keys, sends that field alone, since a resent period would move the reset.
use_table 'del(.apps.hopin)'
run_task field-only 0 "" litellm:keys
use_table 'del(.apps.hopin) | .apps."test-a".parallel += 1'
run_task field-only 0 "" litellm:keys
[ "$(grep -c '^update ' "$FAKE_STATE/bodies")" = 1 ] || fail "field-only: not one update: $(cat "$FAKE_STATE/bodies")"
grep -q '^update .*"max_parallel_requests":6' "$FAKE_STATE/bodies" || fail "field-only: the update holds no limit: $(cat "$FAKE_STATE/bodies")"
! grep -q 'budget_duration\|"models"\|allowed_routes\|max_budget' "$FAKE_STATE/bodies" ||
  fail "field-only: the update holds more than the limit: $(cat "$FAKE_STATE/bodies")"
use_table
echo "a changed field alone sends that field and no period"

# A row's prompt_caching is sent as enable_prompt_caching, true when the row omits it, and read back from the key's metadata,
# so a second run changes nothing.
use_table 'del(.apps.hopin) | .apps."test-b".prompt_caching = false'
run_task caching 0 "" litellm:keys
grep -q '^update .*"enable_prompt_caching":true' <<<"$(grep 'hash-test-a' "$FAKE_STATE/bodies")" &&
  grep -q '^update .*"enable_prompt_caching":false' <<<"$(grep 'hash-test-b' "$FAKE_STATE/bodies")" ||
  fail "caching: the updates do not carry the default and the opt-out: $(cat "$FAKE_STATE/bodies")"
run_task caching 0 "" litellm:keys
grep -q ' 0 changes made' <<<"$output" || fail "caching: a second run changed a key: $output"
use_table
echo "a row's prompt_caching reaches its key as enable_prompt_caching, on by default, and a second run changes nothing"

# Another value under the alias is refused without --replace, naming the flag, and nothing is written.
FAKE_HOPIN_HOLDER=other run_task refused-without-flag 1 "" litellm:key hopin
grep -q 'another key value holds the alias hopin; nothing changed; run again with --replace to replace it$' <<<"$output" ||
  fail "refused-without-flag: the refusal does not name --replace: $output"
[ -z "$writes" ] || fail "refused-without-flag: a write ran: $writes"
echo "another value under the alias is refused without --replace, naming the flag, and nothing is written"

# With --replace the one key that holds the alias is deleted by its hash, never by the alias, and the Secret's value
# is registered with the row's fields and read back; a second run changes nothing.
FAKE_HOPIN_HOLDER=other run_task replacement 0 "" litellm:key hopin --replace
grep -q '^litellm:key: hopin replaced$' <<<"$output" || fail "replacement: the alias is not reported as replaced: $output"
grep -q '^register .*"max_budget":1,' "$FAKE_STATE/bodies" || fail "replacement: the new key does not carry the live amount: $(cat "$FAKE_STATE/bodies")"
[ "$(grep '^write \|^app-key' <<<"$writes" | paste -sd,)" = 'write /key/delete,app-key-on-stdin /key/generate,write /key/generate' ] ||
  fail "replacement: not one delete and then one registration carrying the value on stdin: $writes"
[ "$(grep '^delete ' "$FAKE_STATE/bodies")" = 'delete {"keys":["hash-old-hopin"]}' ] ||
  fail "replacement: the delete does not name the old key by its hash alone: $(cat "$FAKE_STATE/bodies")"
FAKE_HOPIN_HOLDER=other run_task replacement 0 "" litellm:key hopin --replace
grep -q '^litellm:key: hopin unchanged$' <<<"$output" && [ -z "$writes" ] ||
  fail "replacement: a second run did not leave the alias unchanged: $output $writes"
echo "--replace deletes the one old key by its hash, registers the Secret's value and reports it; a second run is unchanged"

# An alias without a key has no amount for --replace to carry, so it is refused, changing nothing; without the flag the key
# is made with the table's amount.
run_task replace-nothing 1 "" litellm:key hopin --replace
grep -q 'the alias hopin holds no key, so --replace has no amount to carry; nothing changed; run without --replace' <<<"$output" ||
  fail "replace-nothing: the refusal does not name the way on: $output"
[ -z "$writes" ] || fail "replace-nothing: a write ran: $writes"
run_task made-without-flag 0 "" litellm:key hopin
grep -q '^litellm:key: hopin made$' <<<"$output" || fail "made-without-flag: the key was not made: $output"
grep -q '^register .*"max_budget":10,' "$FAKE_STATE/bodies" || fail "made-without-flag: the new key does not carry the table's amount: $(cat "$FAKE_STATE/bodies")"
echo "--replace on an alias without a key is refused, and the key is made with the table's amount without it"

# How a failure after the old key's delete says to go on: the command without --replace makes a missing key with the
# table's amount, and the replaced key's amount is named for the page.
replaced_way="the same command again completes it while the alias holds a key; when it holds none, the command without --replace makes the key with keys.yaml's amount, and the old key's max_budget was 1, set it again in LiteLLM's page"
# A failure between the delete and the registration says that the alias holds no key and how to go on.
FAKE_HOPIN_HOLDER=other run_task failed-replacement 1 /key/generate litellm:key hopin --replace
grep -q 'making the key of hopin answered with status 500, not 200; the alias hopin now holds no key; written or possibly written: delete of the old key of hopin; '"$replaced_way"'$' \
  <<<"$output" || fail "failed-replacement: the output does not say the alias holds no key and how to finish: $output"
# The rerun with the flag finds no key and carries nothing, so it is refused; the command without it makes the key.
FAKE_HOPIN_HOLDER=other run_task failed-replacement 1 "" litellm:key hopin --replace
grep -q 'the alias hopin holds no key, so --replace has no amount to carry' <<<"$output" ||
  fail "failed-replacement: the rerun with the flag was not refused: $output"
[ -z "$writes" ] || fail "failed-replacement: the refused rerun wrote: $writes"
FAKE_HOPIN_HOLDER=other run_task failed-replacement 0 "" litellm:key hopin
grep -q '^litellm:key: hopin made$' <<<"$output" || fail "failed-replacement: the command without the flag did not make the key: $output"
grep -q '^register .*"max_budget":10,' "$FAKE_STATE/bodies" || fail "failed-replacement: the made key does not carry the table's amount the failure names: $(cat "$FAKE_STATE/bodies")"
FAKE_TRANSPORT_FAILURE=1 FAKE_HOPIN_HOLDER=other run_task lost-registration 1 /key/generate litellm:key hopin --replace
grep -q 'answered with status 000, not 200; the alias hopin holds no key or the new one; written or possibly written: delete of the old key of hopin, registration of the key of hopin; '"$replaced_way"'$' \
  <<<"$output" || fail "lost-registration: the output does not name the unknown state: $output"
echo "a failure after the delete names the old amount, the rerun with --replace is refused, and the command without it makes the key; a lost answer names the unknown state"

# Once the registration answered 200 the alias holds the new key, so a read-back that differs does not say that the
# same command completes it; litellm:keys is the way on.
for drift in field token; do
  for flag in "" --replace; do
    FAKE_GENERATE_DRIFT="$drift" FAKE_HOPIN_HOLDER="${flag:+other}" run_task "readback-$drift$flag" 1 "" litellm:key hopin $flag
    grep -q 'did not read back with the ' <<<"$output" || fail "readback-$drift$flag: no read-back failure: $output"
    grep -q "; the alias hopin was given the new key; written or possibly written: .*registration of the key of hopin; mise run litellm:keys reports the keys of the alias and corrects their fields\$" \
      <<<"$output" || fail "readback-$drift$flag: the output does not name the real way on: $output"
    ! grep -q 'the same command again completes it' <<<"$output" || fail "readback-$drift$flag: the output promises the same command completes it: $output"
  done
done
run_task readback-field 0 "" litellm:keys
run_task readback-field 0 "" litellm:keys --plan
grep -q ' 0 changes planned' <<<"$output" || fail "readback-field: litellm:keys left the drifted fields: $output"
echo "a read-back that differs after the registration names the new key and litellm:keys, never the same command"

# A signal while a write is unanswered, which the fake applied before the signal reached the task: of litellm:keys it
# says so and names --plan, and of a registration it names it and that the alias may hold the new key.
# The runner notes the pid of mise run, to which the fake sends the signal.
runner=(bash -c 'echo "$$" >"$FAKE_STATE/run" && exec mise run "$@"' run)
FAKE_SIGNAL_AFTER=/budget/new run_task signalled-keys 143 "" litellm:keys
grep -q '^litellm:keys: interrupted after a write; mise run litellm:keys --plan lists what is left$' <<<"$output" ||
  fail "signalled-keys: a signal after a write is not said: $output"
[ "$(grep -c '^write ' <<<"$writes")" = 1 ] || fail "signalled-keys: a write ran after the signal: $writes"
echo "a signal to litellm:keys after a write says so and names the way to list what is left"
FAKE_SIGNAL_AFTER=/key/generate FAKE_HOPIN_HOLDER=other run_task signalled-registration 143 "" litellm:key hopin --replace
grep -q 'interrupted; the alias hopin holds no key or the new one; written or possibly written: delete of the old key of hopin, registration of the key of hopin; '"$replaced_way"'$' \
  <<<"$output" || fail "signalled-registration: the output does not name the registration and the unknown alias: $output"
FAKE_SIGNAL_AFTER=/key/generate run_task signalled-made 143 "" litellm:key hopin
grep -q 'interrupted; the alias hopin holds no key or the new one; written or possibly written: registration of the key of hopin; the same command again completes it$' \
  <<<"$output" || fail "signalled-made: the output does not name the registration and the unknown alias: $output"
runner=(mise run)
echo "a signal during the registration names it and says the alias may hold the new key"

# A failed delete leaves the old key and says the alias may hold no key.
FAKE_HOPIN_HOLDER=other run_task failed-delete 1 /key/delete litellm:key hopin --replace
grep -q 'deleting the old key of hopin answered with status 500, not 200; the alias hopin may hold no key; written or possibly written: delete of the old key of hopin; '"$replaced_way"'$' \
  <<<"$output" || fail "failed-delete: the output does not name the possible delete: $output"
! grep -q '^write /key/generate' <<<"$writes" || fail "failed-delete: a registration ran after the failed delete: $writes"
echo "a failed delete stops before the registration and says the alias may hold no key"

runner=(bash -x "$repository_root/scripts/litellm_keys.sh")
FAKE_HOPIN_HOLDER=other run_task traced-replacement 0 "" key hopin --replace
runner=(mise run)
echo "a --replace run under bash -x prints no value"

for usage in "hopin --replace extra" "hopin --other"; do
  run_task usage 1 "" litellm:key $usage
  grep -q 'usage: scripts/litellm_keys.sh key <app> \[--replace\]' <<<"$output" || fail "usage: '$usage' was not refused as usage: $output"
  [ -z "$writes" ] || fail "usage: '$usage' wrote: $writes"
done
echo "an unknown flag or a second argument is refused as usage before any write"

# The live probe reads the spend log without a key filter, since the key's hash in the request path would be an argument of
# curl, and counts only the rows of its own key: the cache write of the first round and the reads of the later two.
printf '%s\n' "$app_key" >"$work_directory/probe-key"
FAKE_PROBE=1 run_task cache-probe 0 "" litellm:cache-probe "$work_directory/probe-key"
grep -q 'the spend log holds 3 calls of the key since this run began, cache writes 3100, cache reads 5900$' <<<"$output" &&
  grep -q 'held: round 1 wrote the cache, each later round read at least what the round before cached and the spend log counts the reads under the key$' <<<"$output" ||
  fail "cache-probe: the probe did not count the three calls of its key: $output"
echo "the cache probe counts the rows of its key in the unfiltered spend log and passes neither the key nor its hash to curl"

# The hashes of an earlier run's rows must not reach a file either: a here-string longer than a pipe holds is written to a
# temporary file, which a file size limit below the rows' length refuses.
runner=(bash -c 'ulimit -f 80 && exec "$0" "$@"' "$repository_root/scripts/litellm_cache_probe.sh")
FAKE_PROBE=1 FAKE_OLD_ROWS=2000 run_task cache-probe-long-log 0 "" "$work_directory/probe-key"
runner=(mise run)
grep -q 'the spend log holds 3 calls of the key since this run began, cache writes 3100, cache reads 5900$' <<<"$output" ||
  fail "cache-probe-long-log: the probe did not count its calls in a long spend log: $output"
echo "the cache probe holds the rows of its key's hash in no file, however long the spend log is"
