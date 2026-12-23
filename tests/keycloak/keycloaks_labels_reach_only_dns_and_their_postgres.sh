#!/usr/bin/env bash
# Proves that Keycloak's egress policy admits DNS and its Postgres alone. Needs EGRESS_NAMESPACE, CLUSTER_SERVICE,
# OUTSIDE_TARGET and PROBE_IMAGE.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

# Keycloak's egress: a Pod with Keycloak's labels reaches DNS and its Postgres only; one without them is free.
keycloak_labels="$(kubectl --namespace "$EGRESS_NAMESPACE" get networkpolicy keycloak-egress \
  -o jsonpath='{.spec.podSelector.matchLabels}')"
postgres_port="$(kubectl --namespace "$EGRESS_NAMESPACE" get service postgres -o jsonpath='{.spec.ports[0].port}')"
postgres_target="postgres.$EGRESS_NAMESPACE.svc.cluster.local:$postgres_port"
service_port="$(kubectl --namespace "${CLUSTER_SERVICE%/*}" get service "${CLUSTER_SERVICE#*/}" \
  -o jsonpath='{.spec.ports[0].port}')"
service_target="${CLUSTER_SERVICE#*/}.${CLUSTER_SERVICE%/*}.svc.cluster.local:$service_port"
# egress_probe <name> <labels as JSON>: sets probe_log to one "<target> open|closed" line per target.
egress_probe() {
  NAME="$1" LABELS="$2" IMAGE="$PROBE_IMAGE" TARGETS="$postgres_target $service_target $OUTSIDE_TARGET" yq --null-input '
    {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": strenv(NAME), "labels": (strenv(LABELS) | from_yaml)},
     "spec": {"restartPolicy": "Never", "automountServiceAccountToken": false,
       "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"}},
       "containers": [{"name": "probe", "image": strenv(IMAGE),
         "command": ["sh", "-c", "for target; do if nc -z -w 5 \"${target%:*}\" \"${target##*:}\"; then echo \"$target open\"; else echo \"$target closed\"; fi; done", "sh"] + (strenv(TARGETS) | split(" ")),
         "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
    kubectl --namespace "$EGRESS_NAMESPACE" create -f -
  kubectl --namespace "$EGRESS_NAMESPACE" wait "pod/$1" --for=jsonpath='{.status.phase}'=Succeeded --timeout=2m
  probe_log="$(kubectl --namespace "$EGRESS_NAMESPACE" logs "pod/$1")"
  printf '%s\n' "$probe_log"
  kubectl --namespace "$EGRESS_NAMESPACE" delete pod "$1" --wait --timeout=2m
}
egress_probe keycloak-egress-probe "$keycloak_labels"
[ "$probe_log" = "$postgres_target open"$'\n'"$service_target closed"$'\n'"$OUTSIDE_TARGET closed" ] ||
  fail "a Pod with Keycloak's labels $keycloak_labels does not reach exactly its Postgres"
egress_probe free-egress-probe '{}'
[ "$probe_log" = "$postgres_target open"$'\n'"$service_target open"$'\n'"$OUTSIDE_TARGET open" ] ||
  fail "a Pod without Keycloak's labels does not reach every target, so the probe proves no policy"
echo "a Pod with Keycloak's labels resolves names and reaches its Postgres, neither $CLUSTER_SERVICE nor $OUTSIDE_TARGET"
