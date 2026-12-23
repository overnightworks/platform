# shellcheck shell=bash
# Sourced by the cells that read an app's running pod.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

# applied_app_pod <app>: the Kustomization <app> applied the candidate and the Deployment <app> of the namespace <app> is
# Available with as many pods as it has replicas, so their init containers ran to their end and their readiness probes
# answered; sets pod_json to the list of those pods.
applied_app_pod() {
  local app="$1" applied_revision replicas
  applied_revision="$(kubectl --namespace flux-system get kustomization "$app" -o jsonpath='{.status.lastAppliedRevision}')"
  [ "${applied_revision##*@sha1:}" = "$CANDIDATE_REVISION" ] ||
    fail "the Kustomization $app applied '$applied_revision', not the candidate $CANDIDATE_REVISION"
  kubectl --namespace "$app" wait "deployment/$app" --for=condition=Available --timeout=5m
  pod_json="$(kubectl --namespace "$app" get pods --selector "app.kubernetes.io/name=$app" -o json)"
  replicas="$(kubectl --namespace "$app" get deployment "$app" -o jsonpath='{.spec.replicas}')"
  [ "$(jq '.items | length' <<<"$pod_json")" = "$replicas" ] || fail "$app has not as many pods as its $replicas replicas"
}
