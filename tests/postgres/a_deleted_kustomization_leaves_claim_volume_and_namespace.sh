#!/usr/bin/env bash
# Proves that a deleted Kustomization of a Postgres layer takes its inventory with it and leaves the claim, its volume
# and the Namespace, and that the root re-creates it. Needs PROOF_LAYER.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=loader_proof_setup.sh
source "$(dirname "${BASH_SOURCE[0]}")/loader_proof_setup.sh"

# A2: a deleted Kustomization takes its inventory with it and leaves the claim, its volume and the Namespace.
layer="$PROOF_LAYER"
row="prune-proof-$(openssl rand -hex 8)"
sql "$layer" "CREATE TABLE prune_proof (value text); INSERT INTO prune_proof VALUES ('$row')"
claim="$(kubectl --namespace "$layer" get pod postgres-0 \
  -o jsonpath='{.spec.volumes[?(@.name=="data")].persistentVolumeClaim.claimName}')"
kept="$(kubectl --namespace "$layer" get pvc "$claim" -o jsonpath='{.metadata.uid}|{.spec.volumeName}')"
old_pod="$(kubectl --namespace "$layer" get pod postgres-0 -o jsonpath='{.metadata.uid}')"
inventory="$(kubectl --namespace flux-system get kustomization "$layer" \
  -o jsonpath='{range .status.inventory.entries[*]}{.id}{"\n"}{end}')"
for kind in apps_StatefulSet _Service networking.k8s.io_NetworkPolicy; do
  grep -q "_$kind\$" <<<"$inventory" || fail "the inventory of $layer holds no $kind"
done
kubectl --namespace flux-system delete kustomization "$layer" --wait --timeout=3m
kubectl --namespace "$layer" wait pod/postgres-0 --for=delete --timeout=3m
while IFS=_ read -r namespace name group kind; do
  [ -z "$(kubectl get "$kind${group:+.$group}" "$name" ${namespace:+"--namespace=$namespace"} --ignore-not-found -o name)" ] ||
    fail "$kind $namespace/$name outlived the deletion of the Kustomization $layer"
  echo "gone with the Kustomization $layer: $kind $namespace/$name"
done <<<"$inventory"
[ "$(kubectl --namespace "$layer" get pvc "$claim" -o jsonpath='{.metadata.uid}|{.spec.volumeName}')" = "$kept" ] ||
  fail "the claim $layer/$claim is not the one before the deletion"
kubectl get "persistentvolume/${kept#*|}" "namespace/$layer" -o name
echo "the claim $layer/$claim, its volume ${kept#*|} and the Namespace $layer remain"
flux reconcile kustomization flux-system --timeout=5m
kubectl --namespace flux-system wait kustomization "$layer" --for=create --timeout=1m
kubectl --namespace flux-system wait kustomization "$layer" --for=condition=Ready --timeout=5m
kubectl --namespace "$layer" wait pod/postgres-0 --for=condition=Ready --timeout=5m
[ "$(kubectl --namespace "$layer" get pod postgres-0 -o jsonpath='{.metadata.uid}')" != "$old_pod" ] ||
  fail "the Postgres pod of $layer is the one before the deletion"
[ "$(sql "$layer" 'SELECT value FROM prune_proof')" = "$row" ] || fail "the new Postgres pod of $layer lost the row"
echo "the root re-created the Kustomization $layer, and its new Postgres pod reads the row written before"
sql "$layer" 'DROP TABLE prune_proof'
