#!/usr/bin/env bash
# Spec: PD-12: mise run logs:count, run as on the PC against this cluster, prints only counts,
# number statistics and code values of one named event from a writer Pod's lines in Loki, passes a group value of 1 to 40
# characters of the rule's set unchanged (a UUID too), buckets a value that is no code under `other`, refuses a person or
# denied field by name in every option, a field of more than 20 values, a bad name, time or injection-shaped value,
# answers zero counts for no match and names the step when Loki cannot be reached;
# and that Loki answers a bare log selector at the instant path with 400. Needs LOKI_NAMESPACE, ALLOY_NAMESPACE and the
# throwaway SOURCE_NAMESPACE, which the cluster job sets.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
# logs:count runs as on the PC, against this cluster.
export KUBECONFIG="$HOME/.kube/config"
arrival_deadline_seconds=120
writer_name=logs-count-writer
scratch="$(mktemp -d)"

remove_objects() {
  local cell_status=$?
  rm -rf "$scratch"
  delete_object delete namespace --ignore-not-found --wait --timeout=2m "$SOURCE_NAMESPACE"
  end_deletions "$cell_status"
}
trap remove_objects EXIT
kubectl create namespace "$SOURCE_NAMESPACE"

for layer in loki alloy; do
  applied_revision="$(kubectl -n flux-system get kustomization "$layer" -o jsonpath='{.status.lastAppliedRevision}')"
  [ "${applied_revision##*@sha1:}" = "$CANDIDATE_REVISION" ] ||
    fail "the Kustomization $layer applied '$applied_revision', not the candidate $CANDIDATE_REVISION"
done
kubectl -n "$LOKI_NAMESPACE" wait pod/loki-0 --for=condition=Ready --timeout=5m
kubectl -n "$ALLOY_NAMESPACE" wait deployment/alloy --for=condition=Available --timeout=5m

# The writer's lines: known events, numbers and codes, and what must never be printed, a sentence, an e-mail, a
# 32-hex token, a sub and an ip, and a line that is no JSON.
secret="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
uuid=123e4567-e89b-12d3-a456-426614174000
forty_characters="$(printf 'a%.0s' $(seq 40))"
lines="$(
  for row in "agent_a ok 10" "agent_a ok 20" "agent_a failed 30" "agent_b ok 40" "agent_b ok 50"; do
    read -r agent outcome bytes <<<"$row"
    printf '{"event":"turn.ended","agent_id":"%s","outcome":"%s","tools_bytes":%s}\n' "$agent" "$outcome" "$bytes"
  done
  printf '%s\n' '{"event":"loop.suspended","reason":"budget"}' '{"event":"loop.suspended","reason":"budget"}' \
    '{"event":"loop.suspended","reason":"a whole sentence of the user"}' \
    '{"event":"loop.suspended","reason":"person@example.org"}' '{"event":"loop.suspended"}'
  printf '{"event":"session.opened","token":"%s","sub":"%s","ip":"192.0.2.7"}\n' "$secret" "$secret"
  echo 'plain text line with a sentence and no JSON'
  for item in $(seq -w 21); do printf '{"event":"item.seen","item_id":"item_%s"}\n' "$item"; done
  for source in "$uuid" "$uuid" "$forty_characters" "${forty_characters}a" 'A9._:/+-z' 'a@b'; do
    printf '{"event":"source.fetched","source_id":"%s"}\n' "$source"
  done
  echo '{"event":"source.fetched"}'
)"
from="$(date -u -d '-5 minutes' +%Y-%m-%dT%H:%M:%SZ)"
writer_pod "$SOURCE_NAMESPACE" "$writer_name" "$lines"

# logs_count <argument>...: the real task over the writer's namespace and the window; sets output to what it printed,
# errors to what it said on stderr and code to its status. The window ends a minute ahead so that no arrival second
# falls outside it.
logs_count() {
  local to
  to="$(date -u -d '+1 minute' +%Y-%m-%dT%H:%M:%SZ)"
  code=0
  output="$(mise run logs:count "$SOURCE_NAMESPACE" --from "$from" --to "$to" "$@" 2>"$scratch/stderr")" || code=$?
  errors="$(<"$scratch/stderr")"
}
# expect_output <description> <expected output> <argument>...: the task succeeds and prints exactly the expected lines.
expect_output() {
  local description="$1" expected="$2"
  shift 2
  logs_count "$@"
  [ "$code" -eq 0 ] && [ "$output" = "$expected" ] ||
    fail "$description: logs:count $* exited $code and printed '$output' ($errors), not '$expected'"
  echo "$description"
}
# expect_refusal <description> <text the refusal holds> <argument>...: the task fails and names the text; nothing of
# the writer's secrets is printed.
expect_refusal() {
  local description="$1" text="$2"
  shift 2
  logs_count "$@"
  [ "$code" -ne 0 ] && grep -qF -- "$text" <<<"$errors" ||
    fail "$description: logs:count $* exited $code and said '$errors', not a refusal naming '$text'"
  ! grep -qF -e "$secret" -e 192.0.2.7 <<<"$output$errors" ||
    fail "$description: the refusal printed a secret of the writer: $output$errors"
  echo "$description"
}

arrived() {
  logs_count item.seen
  [ "$output" = count=21 ] || return 1
  logs_count loop.suspended
  [ "$output" = count=5 ] || return 1
  logs_count turn.ended
  [ "$output" = count=5 ] || return 1
  logs_count source.fetched
  [ "$output" = count=7 ]
}
until_true "$arrival_deadline_seconds" "the writer's lines are in Loki" arrived

# 1. Counts per event over the window.
expect_output "counts turn.ended over the window" count=5 turn.ended
expect_output "counts loop.suspended over the window" count=5 loop.suspended
# 2. --where, and --by with two fields.
expect_output "--where keeps the lines of one code" count=4 turn.ended --where outcome=ok
expect_output "--by with two fields prints one line per pair" \
  $'agent_a failed count=1\nagent_a ok count=2\nagent_b ok count=2' turn.ended --by agent_id --by outcome
# 3. The statistics against the known numbers, whole and per group.
expect_output "--number prints count, sum, median, p95 and max" \
  'count=5 tools_bytes.count=5 tools_bytes.sum=150 tools_bytes.median=30 tools_bytes.p95=48 tools_bytes.max=50' \
  turn.ended --number tools_bytes
expect_output "--number per group" \
  $'agent_a count=3 tools_bytes.count=3 tools_bytes.sum=60 tools_bytes.median=20 tools_bytes.p95=29 tools_bytes.max=30\nagent_b count=2 tools_bytes.count=2 tools_bytes.sum=90 tools_bytes.median=45 tools_bytes.p95=49.5 tools_bytes.max=50' \
  turn.ended --by agent_id --number tools_bytes
# 4. A sentence and an e-mail are counted under other and never printed.
expect_output "a sentence and an e-mail are counted under other and a missing value under absent" \
  $'absent count=1\nbudget count=2\nother count=2' loop.suspended --by reason
# 4b. A group value of 1 to 40 characters from the rule's set passes unchanged, whichever character of the set it holds.
expect_output "a UUID, a value of 40 characters and every character of the set pass; one of 41 characters or with an at sign is other; a missing one is absent" \
  "$uuid count=2"$'\nA9._:/+-z count=1\n'"$forty_characters count=1"$'\nabsent count=1\nother count=2' \
  source.fetched --by source_id
# 5. A person or denied field is refused by name in every option, a value of it never tested.
for field in token sub ip; do
  expect_refusal "--where refuses $field" "field $field is refused" session.opened --where "$field=$secret"
  expect_refusal "--by refuses $field" "field $field is refused" session.opened --by "$field"
  expect_refusal "--number refuses $field" "field $field is refused" session.opened --number "$field"
done
expect_refusal "--where refuses a stream label" "refused as a stream label" turn.ended --where pod=writer
expect_refusal "--by refuses a stream label" "refused as a stream label" turn.ended --by pod
expect_refusal "a field with a denied suffix is refused" "denied suffix" turn.ended --by wait_seconds
# 6. A field with more than 20 values is refused with its count.
expect_refusal "a field of 21 values is refused with its count" "21 distinct values" item.seen --by item_id
# 7. A bad event name, field name or time is refused.
expect_refusal "a bad event name is refused" "event name pattern" Bad_Event
expect_refusal "a bad field name is refused" "no snake_case field name" turn.ended --by Bad-Field
expect_refusal "an option given with an equals sign names the next-argument form" "takes its value as the next argument" turn.ended --by=outcome
(from=yesterday && expect_refusal "a bad time is refused" "no RFC 3339 UTC time" turn.ended)
# 8. An injection-shaped value is refused before any query.
expect_refusal "an injection-shaped --where value is refused" "no code" turn.ended --where 'outcome=ok" or 1=1 #'
expect_output "a value of 40 characters is accepted" count=0 turn.ended --where "outcome=$forty_characters"
expect_refusal "a value of 41 characters is refused" "no code" turn.ended --where "outcome=${forty_characters}a"
expect_refusal "a value with an at sign is refused" "no code" turn.ended --where 'outcome=a@b'
expect_refusal "a value with an umlaut is refused" "no code" turn.ended --where 'outcome=schön'
# 9. No match: zero counts and exit 0.
expect_output "no match is zero counts" count=0 nothing.here
# 10. Loki that cannot be reached: the step is named.
unreachable_kubeconfig="$scratch/unreachable.yaml"
kubectl config view --raw --minify | yq '.clusters[0].cluster.server = "https://127.0.0.1:1"' >"$unreachable_kubeconfig"
KUBECONFIG="$unreachable_kubeconfig" logs_count turn.ended
[ "$code" -ne 0 ] && grep -qF 'step count:' <<<"$errors" ||
  fail "with no answer logs:count exited $code and said '$errors', not a failure naming its step"
echo "an unreachable Loki fails naming the step"
# 11. A bare log selector at the instant path is answered 400, so no line can leave through it.
log_selector="$(jq -rn --arg selector "{namespace=\"$SOURCE_NAMESPACE\"}" '$selector | @uri')"
refusal="$(kubectl get --raw "/api/v1/namespaces/$LOKI_NAMESPACE/services/loki:3100/proxy/loki/api/v1/query?query=$log_selector" 2>&1)" &&
  fail "a bare log selector at the instant path was answered: $refusal"
grep -qF BadRequest <<<"$refusal" || fail "a bare log selector at the instant path was refused with '$refusal', not 400"
echo "a bare log selector at the instant path is answered 400"
