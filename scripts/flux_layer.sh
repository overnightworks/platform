# shellcheck shell=bash
# Sourced by scripts/pause_or_resume_attestation_check.sh and scripts/take_platform_offline_or_online.sh: the one owner,
# for these two, of suspending a Flux Kustomization, resuming it and waiting for it; the db:load-dump task in mise.toml
# uses the flux CLI. The caller sets layer, the Kustomization's name; wait_seconds and poll_seconds, the bounds of every
# wait; way_back, what to do after a wait that ran out; and fail <what happened> <way back>, which ends the task.

flux_namespace=flux-system
field_manager=flux-client-side-apply

# wait_until <what> <command>...: the command passes within the wait.
wait_until() {
  local what="$1" deadline=$((SECONDS + wait_seconds))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$what did not happen within $wait_seconds seconds" "$way_back"
    sleep "$poll_seconds"
  done
}

# The root Kustomization applies the layer on every reconcile and takes over the fields that managers whose name starts
# with kubectl set; flux-client-side-apply is the manager its apply keeps, so a field it owns holds until resume_layer.
# suspend <json value>: the value of spec.suspend, null for absent as Git declares it.
suspend() {
  kubectl --namespace "$flux_namespace" patch kustomization "$layer" --field-manager="$field_manager" --type merge \
    --patch "{\"spec\":{\"suspend\":$1}}" >/dev/null
}

reconciled() {
  [ "$(kubectl --namespace "$flux_namespace" get kustomization "$layer" --output jsonpath='{.status.lastHandledReconcileAt}')" = "$1" ]
}
layer_ready() {
  [ "$(kubectl --namespace "$flux_namespace" get kustomization "$layer" \
    --output jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" = True ]
}

# resume_layer: clears the suspend, asks Flux to reconcile and waits until the controller handled that request, whose
# token is fresh so that an earlier reconcile never counts.
resume_layer() {
  local token
  token="$(date +%s%N)"
  suspend null
  kubectl --namespace "$flux_namespace" annotate kustomization "$layer" "reconcile.fluxcd.io/requestedAt=$token" \
    --field-manager="$field_manager" --overwrite >/dev/null
  wait_until "Flux handling the reconcile of $layer" reconciled "$token"
}
