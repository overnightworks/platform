#!/usr/bin/env bash
# a_database_outage_turns_the_pods_unready_and_restarts_none.sh <namespace> <deployment> <container> <postgres>: with the
# app's Postgres StatefulSet at zero every pod of the Deployment turns unready, the same pods still run with the restart
# counts they had once its liveness probe had time to give up, and they turn Ready again with Postgres back. A Deployment
# whose container declares no liveness probe fails the call. The layer that applies Postgres is suspended meanwhile.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
usage="usage: a_database_outage_turns_the_pods_unready_and_restarts_none.sh <namespace> <deployment> <container> <postgres>"
namespace="${1:?$usage}"
deployment="${2:?$usage}"
container="${3:?$usage}"
postgres="${4:?$usage}"

deployment_json="$(kubectl --namespace "$namespace" get deployment "$deployment" -o json)"
selector="$(jq --raw-output '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")' <<<"$deployment_json")"
# The probe gives up after failureThreshold periods and one timeout, and the kubelet counts the restart only after the
# container it kills has ended, within its grace period; one period more lets its last attempt surely end. The API server
# fills every field read here.
wait_seconds="$(jq --arg container "$container" '.spec.template.spec as $pod
  | $pod.containers[] | select(.name == $container) | .livenessProbe // empty
  | .periodSeconds * (.failureThreshold + 1) + .timeoutSeconds
    + (.terminationGracePeriodSeconds // $pod.terminationGracePeriodSeconds)' <<<"$deployment_json")"
[ -n "$wait_seconds" ] || fail "the container $container of the Deployment $namespace/$deployment declares no liveness probe"
replicas="$(kubectl --namespace "$namespace" get statefulset "$postgres" -o jsonpath='{.spec.replicas}')"
layer="$(kubectl --namespace "$namespace" get statefulset "$postgres" -o jsonpath='{.metadata.labels.kustomize\.toolkit\.fluxcd\.io/name}')"
[ -n "$layer" ] || fail "no Flux layer applies the StatefulSet $namespace/$postgres"

pods() { kubectl --namespace "$namespace" get pods --selector "$selector" -o json; }
# ready_is <True|False>: there are pods and the Ready condition of each has that status.
ready_is() {
  pods | jq --exit-status --arg status "$1" \
    '.items | length > 0 and all(.[]; any(.status.conditions[]?; .type == "Ready" and .status == $status))' >/dev/null
}
# running_pods: one line per pod, its name, uid and the container's restart count, for a container that runs.
running_pods() {
  pods | jq --raw-output --arg container "$container" '.items[] | . as $pod
    | .status.containerStatuses[] | select(.name == $container and .state.running)
    | "\($pod.metadata.name) \($pod.metadata.uid) restarts=\(.restartCount)"' | sort
}

layer_suspended=""
postgres_stopped=""
# Postgres is back before Flux is, so that Flux never finds it at zero.
restore() {
  local cell_status=$?
  if [ -n "$postgres_stopped" ]; then
    kubectl --namespace "$namespace" scale statefulset "$postgres" --replicas="$replicas" ||
      { echo "::error::Postgres was not scaled back to $replicas replicas"; cell_status=1; }
    kubectl --namespace "$namespace" rollout status statefulset "$postgres" --timeout=3m ||
      { echo "::error::Postgres is not ready"; cell_status=1; }
  fi
  if [ -n "$layer_suspended" ]; then
    flux resume kustomization "$layer" || { echo "::error::the layer $layer was not resumed"; cell_status=1; }
  fi
  kubectl --namespace "$namespace" wait "deployment/$deployment" --for=condition=Available --timeout=5m ||
    { echo "::error::$deployment is not Available"; cell_status=1; }
  exit "$cell_status"
}
trap restore EXIT

kubectl --namespace "$namespace" rollout status deployment "$deployment" --timeout=5m
until_true 120 "every pod of $deployment is Ready" ready_is True
before="$(running_pods)"
[ -n "$before" ] || fail "no container $container of $deployment runs"
printf 'before the outage:\n%s\n' "$before"

layer_suspended=1
flux suspend kustomization "$layer"
postgres_stopped=1
kubectl --namespace "$namespace" scale statefulset "$postgres" --replicas=0
until_true 180 "every pod of $deployment is unready with Postgres at zero" ready_is False
echo "every pod of $deployment is unready with $postgres at zero"

echo "waiting $wait_seconds seconds, longer than the liveness probe needs to give up"
sleep "$wait_seconds"
during="$(running_pods)"
[ "$during" = "$before" ] ||
  fail "in the outage the pods of $deployment did not keep running without a restart: '$during', before '$before'"
ready_is False || fail "a pod of $deployment turned Ready with $postgres at zero"
echo "the same pods of $deployment still run, unready, with the restart counts they had"

kubectl --namespace "$namespace" scale statefulset "$postgres" --replicas="$replicas"
kubectl --namespace "$namespace" rollout status statefulset "$postgres" --timeout=3m
until_true 180 "every pod of $deployment is Ready with Postgres back" ready_is True
after="$(running_pods)"
[ "$after" = "$before" ] || fail "with Postgres back the pods of $deployment are not the same: '$after', before '$before'"
echo "the same pods of $deployment are Ready again with $postgres back"
