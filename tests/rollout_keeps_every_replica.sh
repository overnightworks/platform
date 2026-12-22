#!/usr/bin/env bash
# Usage: tests/rollout_keeps_every_replica.sh <namespace> <deployment>
# The Deployment runs two replicas or more and is rolled out with every pod Ready, and a rollout restart then keeps
# every replica available in every status the Deployment reports from the restart's start to its end.
set -euo pipefail
# shellcheck source=failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/failure.sh"

namespace="$1"
deployment="$2"
in_namespace() { kubectl --namespace "$namespace" "$@"; }

status_log="$(mktemp)"
watch_pid=""
cleanup() {
  [ -z "$watch_pid" ] || kill "$watch_pid" 2>/dev/null || true
  rm -f "$status_log"
}
trap cleanup EXIT

replicas="$(in_namespace get deployment "$deployment" -o jsonpath='{.spec.replicas}')"
[ "$replicas" -ge 2 ] || fail "the Deployment $deployment runs $replicas replicas, not two or more"
in_namespace rollout status "deployment/$deployment" --timeout=5m
ready="$(in_namespace get deployment "$deployment" -o jsonpath='{.status.readyReplicas}')"
[ "$ready" = "$replicas" ] || fail "the Deployment $deployment has $ready Ready pods, not $replicas"
echo "the Deployment $deployment has $ready of $replicas pods Ready"

# A watch started before the restart reports every change of the Deployment's status as one line of generation,
# observed generation, replicas, updated replicas and available replicas, an omitted count being empty; a drop below the
# replicas that recovers between two reads is a reported line all the same. The restart is complete when this same watch
# reports the restarted generation observed with every replica updated and available and no old pod left, so that no
# line queued behind it is missed. It is kubectl itself that runs in the background, so that killing its pid ends the
# watch.
restart_is_reported_complete() {
  awk -F, -v first="$first_generation" -v replicas="$replicas" \
    'END { exit !($1 > first && $2 == $1 && $3 == replicas && $4 == replicas && $5 == replicas) }' "$status_log"
}
first_generation="$(in_namespace get deployment "$deployment" -o jsonpath='{.metadata.generation}')"
kubectl --namespace "$namespace" get deployment "$deployment" --watch \
  -o jsonpath='{.metadata.generation},{.status.observedGeneration},{.status.replicas},{.status.updatedReplicas},{.status.availableReplicas}{"\n"}' >"$status_log" &
watch_pid=$!
until_true 30 "the watch of $deployment reported its first status" [ -s "$status_log" ]
# Flux removes what a manager whose name starts with kubectl set, the default kubectl-rollout included, which would undo
# the restart under the watch; flux-client-side-apply is the manager its apply keeps.
in_namespace rollout restart "deployment/$deployment" --field-manager=flux-client-side-apply >/dev/null
until_true 300 "the watch of $deployment reported the restart complete with all $replicas replicas available" restart_is_reported_complete
kill -0 "$watch_pid" 2>/dev/null || fail "the watch of $deployment ended before the rollout restart did"
lowest="$(awk -F, 'NR == 1 || $5 + 0 < lowest { lowest = $5 + 0 } END { print lowest }' "$status_log")"
[ "$lowest" -ge "$replicas" ] || fail "the Deployment $deployment had $lowest of $replicas pods available during the rollout restart"
ready="$(in_namespace get deployment "$deployment" -o jsonpath='{.status.readyReplicas}')"
[ "$ready" = "$replicas" ] || fail "the Deployment $deployment has $ready Ready pods after the rollout, not $replicas"
echo "the Deployment $deployment had every replica available in all $(wc -l <"$status_log") reported statuses of the rollout restart, and has $ready Ready again"
