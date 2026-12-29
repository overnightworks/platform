#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
workers=(music-worker scoring-worker)

cleanup() {
  kubectl --namespace "$SONGMAKER_NAMESPACE" delete pod scoring-egress-probe free-egress-probe gpu-egress-probe --ignore-not-found --wait --timeout=2m
}
trap cleanup EXIT

# Both workers are the candidate's, Available with one Ready pod at a full app ref, so their lease-based readiness
# probes (the readiness file under /tmp plus a live owner lease) passed, and neither asks for the GPU; what the images
# cost the runner is printed.
applied_revision="$(kubectl --namespace flux-system get kustomization songmaker -o jsonpath='{.status.lastAppliedRevision}')"
[ "${applied_revision##*@sha1:}" = "$CANDIDATE_REVISION" ] ||
  fail "the Kustomization songmaker applied '$applied_revision', not the candidate $CANDIDATE_REVISION"
for worker in "${workers[@]}"; do
  kubectl --namespace "$SONGMAKER_NAMESPACE" wait "deployment/$worker" --for=condition=Available --timeout=3m
  state="$(kubectl --namespace "$SONGMAKER_NAMESPACE" get deployment "$worker" -o jsonpath='{.status.readyReplicas}|{.spec.strategy.type}')"
  [ "$state" = "1|Recreate" ] || fail "the Deployment $worker reads '$state', not one Ready pod and Recreate"
  image="$(kubectl --namespace "$SONGMAKER_NAMESPACE" get deployment "$worker" -o jsonpath='{.spec.template.spec.containers[*].image}')"
  [[ $image =~ ^ghcr[.]io/${GITHUB_REPOSITORY_OWNER,,}/[^[:space:]:@]+:[^[:space:]@]+@sha256:[0-9a-f]{64}$ ]] ||
    fail "the Deployment $worker runs '$image', not one full app ref"
  resources="$(kubectl --namespace "$SONGMAKER_NAMESPACE" get deployment "$worker" \
    -o jsonpath='{.spec.template.spec.containers[*].resources} {.spec.template.spec.initContainers[*].resources}')"
  [[ $resources != *nvidia.com/gpu* ]] || fail "the Deployment $worker asks for the GPU: $resources"
  echo "the Deployment $worker is Available with one Ready pod and Recreate, at $image, and asks for no GPU"
done
kubectl --namespace "$SONGMAKER_NAMESPACE" get events --field-selector reason=Pulled \
  -o jsonpath='{range .items[*]}{.message}{"\n"}{end}'
df --human-readable /

# Each worker's own container runs the object store cell's client, so the key file, the settings and the NetworkPolicies
# are that pod's: the music worker writes, lists and deletes in the app's bucket, and the scoring worker reads it, gets 403
# on every write and reaches no other bucket. It runs before any probe Pod takes a worker's labels, since
# `kubectl exec deployment/...` could pick that Pod.
client="$(dirname "${BASH_SOURCE[0]}")/../objectstore/client.py"
# in_worker <deployment> <client argument>...
in_worker() {
  kubectl --namespace "$SONGMAKER_NAMESPACE" exec --stdin "deployment/$1" -- /app/.venv/bin/python - "${@:2}" <"$client"
}
other_bucket="$(grep -m1 -vxF "$SONGMAKER_NAMESPACE" infrastructure/objectstore/namespaces.txt)"
object_key="cell-worker-$(openssl rand -hex 4)"
in_worker music-worker put SONGMAKER_S3_BUCKET "$object_key"
listed="$(in_worker music-worker digests SONGMAKER_S3_BUCKET)"
grep -qF "$object_key" <<<"$listed" || fail "the music worker does not list the object it put"
in_worker scoring-worker read-only SONGMAKER_S3_BUCKET "$object_key" "$other_bucket"
in_worker music-worker delete SONGMAKER_S3_BUCKET "$object_key"
echo "the music worker writes, lists and deletes in the app's bucket, and the scoring worker only reads it"

postgres_target="postgres.$SONGMAKER_NAMESPACE.svc.cluster.local:$(kubectl --namespace "$SONGMAKER_NAMESPACE" get service postgres -o jsonpath='{.spec.ports[0].port}')"
redis_target="redis.$SONGMAKER_NAMESPACE.svc.cluster.local:$(kubectl --namespace "$SONGMAKER_NAMESPACE" get service redis -o jsonpath='{.spec.ports[0].port}')"
service_port="$(kubectl --namespace "${CLUSTER_SERVICE%/*}" get service "${CLUSTER_SERVICE#*/}" -o jsonpath='{.spec.ports[0].port}')"
service_target="${CLUSTER_SERVICE#*/}.${CLUSTER_SERVICE%/*}.svc.cluster.local:$service_port"
targets=("$postgres_target" "$redis_target" "$service_target" "$OUTSIDE_TARGET")
store_url="$(kubectl --namespace "$SONGMAKER_NAMESPACE" get deployment scoring-worker \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="AWS_ENDPOINT_URL_S3")].value}')"
store_target="${store_url#http://}"

# A Pod with the scoring worker's labels reaches its Postgres, its Redis and the object store and neither the API server
# nor the internet; one without them reaches the four targets besides the store, whose own policy refuses it, so the probe
# proves the worker's policy.
scoring_labels="$(kubectl --namespace "$SONGMAKER_NAMESPACE" get networkpolicy scoring-worker -o jsonpath='{.spec.podSelector.matchLabels}')"
egress_probe "$SONGMAKER_NAMESPACE" scoring-egress-probe "$scoring_labels" "$postgres_target" "$redis_target" "$store_target" "!$service_target" "!$OUTSIDE_TARGET"
[ "$probe_log" = "$postgres_target open"$'\n'"$redis_target open"$'\n'"$store_target open"$'\n'"$service_target closed"$'\n'"$OUTSIDE_TARGET closed" ] ||
  fail "a Pod with the scoring worker's labels $scoring_labels does not reach exactly Postgres, Redis and the object store"
egress_probe "$SONGMAKER_NAMESPACE" free-egress-probe '{}' "${targets[@]}"
[ "$probe_log" = "$postgres_target open"$'\n'"$redis_target open"$'\n'"$service_target open"$'\n'"$OUTSIDE_TARGET open" ] ||
  fail "a Pod without the scoring worker's labels does not reach every target, so the probe proves no policy"
echo "a Pod with the scoring worker's labels resolves names and reaches Postgres, Redis and the object store, neither $CLUSTER_SERVICE nor $OUTSIDE_TARGET"

# The GPU worker runs no pod here: a Pod with its labels reaches its Redis and not the object store, and its template names
# no Secret of the bucket.
gpu_labels="$(kubectl --namespace "$SONGMAKER_NAMESPACE" get networkpolicy acestep-worker -o jsonpath='{.spec.podSelector.matchLabels}')"
egress_probe "$SONGMAKER_NAMESPACE" gpu-egress-probe "$gpu_labels" "$redis_target" "!$store_target"
[ "$probe_log" = "$redis_target open"$'\n'"$store_target closed" ] ||
  fail "a Pod with the GPU worker's labels $gpu_labels does not reach Redis with the object store closed"
kubectl --namespace "$SONGMAKER_NAMESPACE" get deployment acestep-worker -o json |
  jq --exit-status '.spec.template.spec | tostring | contains("object-store") | not' >/dev/null ||
  fail "the Deployment acestep-worker's template names a Secret of the bucket"
echo "a Pod with the GPU worker's labels gets no connection to the object store, and acestep-worker names no Secret of the bucket"
