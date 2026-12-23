#!/usr/bin/env bash
# Spec: OPS-100, OPS-101, PD-18.
# In k3d, the real LiteLLM with the job's dummy provider keys, asked over a port-forward through the key check's own
# request and judgement (scripts/litellm_provider_key.sh): every anthropic/ and openai/ model of LiteLLM's configuration
# names the key variable the pass-through reads; each provider's refusal of its dummy key reads as red; the two requests
# grow only tables that PD-18 of docs/personal-data.md names, counted over every table of LiteLLM's database once the
# batch writer ran; with a wrong master key each provider reads as not checked; and neither an answer nor LiteLLM's log
# holds a key. Prints verdicts and table counts, never a key or an answer.
# Needs LITELLM_NAMESPACE and RUNNER_TEMP.
set -euo pipefail
{ set +x; } 2>/dev/null
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=port_forward_admin.sh
source "$(dirname "${BASH_SOURCE[0]}")/port_forward_admin.sh"
# shellcheck source=../../scripts/litellm_provider_key.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/litellm_provider_key.sh"
namespace="$LITELLM_NAMESPACE"
read_timeout_seconds=60
# LiteLLM writes its queued rows every 10 to 15 seconds, so two counts this far apart that agree hold every row.
batch_seconds=35
providers=(anthropic openai)
forward="" local_port="" master_key=""
trap '[ -z "$forward" ] || kill "$forward" 2>/dev/null || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for deployment in litellm agent-egress; do
  kubectl --namespace "$namespace" rollout status "deployment/$deployment" --timeout=5m
done
config_map="$(kubectl --namespace "$namespace" get deployment litellm \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')"
config="$(kubectl --namespace "$namespace" get configmap "$config_map" -o jsonpath='{.data.config\.yaml}')"
for provider in "${providers[@]}"; do
  read -r models others < <(PROVIDER="$provider" VARIABLE="os.environ/${provider^^}_API_KEY" yq '
    [.model_list[].litellm_params | select((.model | split("/") | .[0]) == strenv(PROVIDER))] |
    (length | tostring) + " " + ([.[] | select(.api_key != strenv(VARIABLE))] | length | tostring)' <<<"$config")
  [ "$models" -gt 0 ] && [ "$others" = 0 ] ||
    fail "of $models $provider/ models in LiteLLM's configuration, $others name another key than ${provider^^}_API_KEY"
  echo "each of the $models $provider/ models names ${provider^^}_API_KEY, which the pass-through reads"
done

open_port_forward litellm-provider-key-port-forward.log
keys=("$master_key")
for provider in "${providers[@]}"; do
  provider_key="$(litellm_secret_value "${provider}_key")"
  [ -n "$provider_key" ] || fail "the Secret litellm holds no ${provider}_key"
  echo "::add-mask::$provider_key"
  keys+=("$provider_key")
done
# holds_no_key <what> <text>: the text holds neither the master key nor a provider key.
holds_no_key() {
  local key
  for key in "${keys[@]}"; do
    [[ $2 != *"$key"* ]] || fail "$1 holds a key"
  done
}

# table_counts: each table of LiteLLM's database and its rows, a line <table>|<rows>.
table_counts() {
  kubectl --namespace "$namespace" exec --stdin postgres-0 -- \
    psql --no-psqlrc --set ON_ERROR_STOP=1 --tuples-only --no-align <<'SQL'
SELECT c.relname, (xpath('/row/n/text()',
    query_to_xml(format('SELECT count(*) AS n FROM %I.%I', s.nspname, c.relname), false, true, '')))[1]::text
FROM pg_class c JOIN pg_namespace s ON s.oid = c.relnamespace
WHERE c.relkind = 'r' AND s.nspname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1;
SQL
}
# settle_counts: sets counts once two counts a batch apart agree, so that no write of an earlier call is still queued.
counts=""
settle_counts() {
  local earlier
  counts="$(table_counts)"
  for _ in $(seq 6); do
    sleep "$batch_seconds"
    earlier="$counts"
    counts="$(table_counts)"
    [ "$counts" != "$earlier" ] || return 0
  done
  fail "the rows of LiteLLM's tables did not settle"
}
rows_of() { awk -F'|' -v table="$1" '$1 == table { print $2 }' <<<"$2"; }

# ask_and_judge <provider>: the key check's request with the key in key_value, judged; the answer holds no key.
ask_and_judge() {
  answer="$(ask_litellm_for_models "$1" "$local_port")" || fail "LiteLLM did not answer the request for $1's models"
  holds_no_key "the answer for $1's models" "$answer"
  judge_litellm_answer "$1" "$answer"
}
# shape: the answer's status and the fields a verdict reads, none of which quotes a key.
shape() {
  echo "status ${answer##*$'\n'}, type, error.type and error.code $(yq -p json -o json -I0 \
    '[.type, .error.type, .error.code]' <<<"${answer%$'\n'*}" 2>/dev/null || echo "of no JSON")"
}

settle_counts
before="$counts"
for provider in "${providers[@]}"; do
  key_value="$master_key"
  ask_and_judge "$provider"
  [ "$outcome" = red ] ||
    fail "the dummy $provider key read as $outcome: $reason, not red; $(shape)"
  echo "the dummy $provider key reads as red: $reason; $(shape)"
done

both_logged() {
  local rows
  rows="$(rows_of LiteLLM_SpendLogs "$(table_counts)")"
  [ "$rows" -ge $(($(rows_of LiteLLM_SpendLogs "$before") + ${#providers[@]})) ]
}
until_true 120 "LiteLLM's spend log holds a row for each of the two requests" both_logged
settle_counts
documented="$(awk '/^- PD-18:/ { listing = 1 } listing && /^$/ { exit } listing' docs/personal-data.md |
  grep -oE 'LiteLLM_[A-Za-z]+' | LC_ALL=C sort -u)"
[ -n "$documented" ] || fail "PD-18 of docs/personal-data.md names no table"
grown="$(LC_ALL=C join -t '|' <(LC_ALL=C sort <<<"$before") <(LC_ALL=C sort <<<"$counts") |
  awk -F'|' '$3 > $2 { print $1 " " $3 - $2 }')"
echo "of $(wc -l <<<"$before") tables of LiteLLM's database the two requests grew, by rows:" $grown
undocumented="$(LC_ALL=C comm -23 <(cut -d ' ' -f 1 <<<"$grown" | LC_ALL=C sort) <(echo "$documented"))"
[ -z "$undocumented" ] || fail "tables that PD-18 of docs/personal-data.md does not name grew:" $undocumented

for provider in "${providers[@]}"; do
  key_value="sk-wrong-$(openssl rand -hex 16)"
  ask_and_judge "$provider"
  [ "$outcome: $reason" = "unchecked: LiteLLM answered HTTP 401" ] ||
    fail "a wrong master key read as $outcome: $reason for $provider, not as not checked; $(shape)"
  echo "a wrong master key reads for $provider as not checked: $reason"
done
litellm_log="$(kubectl --namespace "$namespace" logs deployment/litellm)"
holds_no_key "LiteLLM's log" "$litellm_log"
echo "no answer and no line of LiteLLM's log holds the master key or a provider key"
