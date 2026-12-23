#!/usr/bin/env bash
# Proves the default storage class, and each Postgres namespace's claim and Kustomization. Needs POSTGRES_NAMESPACES,
# POSTGRES_BASE, SECRETS_LAYER and POSTGRES_LAYER_DEPENDENCIES.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

# A1: one default class with Retain; each Postgres Ready as its image's postgres user on a bound claim of it.
default_classes="$(kubectl get storageclass \
  -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}')"
[ "$(grep -c . <<<"$default_classes")" = 1 ] || fail "the cluster has not exactly one default class: '$default_classes'"
reclaim_policy="$(kubectl get storageclass "$default_classes" -o jsonpath='{.reclaimPolicy}')"
[ "$reclaim_policy" = Retain ] || fail "the default class $default_classes reclaims with $reclaim_policy, not Retain"
echo "the one default class $default_classes retains released volumes"
for namespace in $POSTGRES_NAMESPACES; do
  kubectl --namespace "$namespace" wait pod/postgres-0 --for=condition=Ready --timeout=5m
  read -r uid postgres_uid < <(kubectl --namespace "$namespace" exec postgres-0 --container postgres -- \
    sh -c 'echo "$(id -u) $(id -u postgres)"')
  [ "$uid" = "$postgres_uid" ] && [ "$uid" != 0 ] ||
    fail "Postgres in $namespace runs as uid $uid, not as the image's postgres user $postgres_uid"
  claim="$(kubectl --namespace "$namespace" get pod postgres-0 \
    -o jsonpath='{.spec.volumes[?(@.name=="data")].persistentVolumeClaim.claimName}')"
  state="$(kubectl --namespace "$namespace" get pvc "$claim" \
    -o jsonpath='{.status.phase}|{.spec.storageClassName}|{.metadata.annotations.kustomize\.toolkit\.fluxcd\.io/prune}')"
  [ "$state" = "Bound|$default_classes|disabled" ] ||
    fail "the claim $namespace/$claim reads '$state', not Bound on $default_classes with prune disabled"
  # The provisioner creates the volume only after the helper pod, which admission judged, made its directory.
  volume="$(kubectl --namespace "$namespace" get pvc "$claim" -o jsonpath='{.spec.volumeName}')"
  path="$(kubectl get pv "$volume" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')"
  [[ $path == */"$namespace/$claim" ]] || fail "the volume $volume of $namespace/$claim lies at '$path', not at <namespace>/<claim>"
  kubectl --namespace "$namespace" exec postgres-0 --container postgres -- \
    pg_isready --username="$namespace" --dbname="$namespace"
  echo "Postgres in $namespace is Ready as uid $uid on $claim, bound to $volume at $path; pg_isready passes as $namespace"
done

# A1b: each Postgres namespace's Kustomization, named like it as db:load-dump assumes, holds the base's objects of the
# namespace and depends on every layer in POSTGRES_LAYER_DEPENDENCIES; no other Kustomization holds an object of
# the namespace but the Secrets platform-secrets serves and the Job `pull` that the namespace's own pull layer
# `<namespace>-pull` holds, which lives in the app namespace since `ghcr-pull` does.
inventory_ids() { kubectl --namespace flux-system get kustomization "$1" \
  -o jsonpath='{range .status.inventory.entries[*]}{.id}{"\n"}{end}'; }
all_kustomizations="$(kubectl --namespace flux-system get kustomizations -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')"
[ -n "$all_kustomizations" ] || fail "flux-system holds no Kustomization"
for namespace in $POSTGRES_NAMESPACES; do
  held="$(inventory_ids "$namespace")"
  while IFS= read -r id; do
    grep -qxF "$id" <<<"$held" || fail "the Kustomization $namespace does not hold $id of $POSTGRES_BASE"
  done < <(NAMESPACE="$namespace" yq --no-doc \
    'strenv(NAMESPACE) + "_" + .metadata.name + "_" + ((.apiVersion | select(contains("/")) | sub("/.*", "")) // "") + "_" + .kind' \
    "$POSTGRES_BASE/postgres.yaml")
  while IFS= read -r other; do
    [ "$other" != "$namespace" ] || continue
    other_ids="$(inventory_ids "$other")"
    foreign="$(grep "^${namespace}_" <<<"$other_ids" || true)"
    [ "$other" != "${SECRETS_LAYER#*/}" ] || foreign="$(grep -v '__Secret$' <<<"$foreign" || true)"
    [ "$other" != "$namespace-pull" ] || foreign="$(grep -vxF "${namespace}_pull_batch_Job" <<<"$foreign" || true)"
    [ -z "$foreign" ] || fail "the Kustomization $other holds ${foreign//$'\n'/ } of namespace $namespace, which $namespace owns"
  done <<<"$all_kustomizations"
  dependencies="$(kubectl --namespace flux-system get kustomization "$namespace" -o jsonpath='{.spec.dependsOn[*].name}')"
  for dependency in $POSTGRES_LAYER_DEPENDENCIES; do
    [[ " $dependencies " == *" $dependency "* ]] || fail "the Kustomization $namespace does not depend on $dependency"
  done
  echo "the Kustomization $namespace holds the objects of $POSTGRES_BASE, alone but for Secrets and its pull Job, and depends on $POSTGRES_LAYER_DEPENDENCIES"
done
