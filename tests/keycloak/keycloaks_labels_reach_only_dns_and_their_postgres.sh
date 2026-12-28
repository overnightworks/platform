#!/usr/bin/env bash
# Proves that Keycloak's egress policy admits DNS and its Postgres alone. Needs EGRESS_NAMESPACE, CLUSTER_SERVICE,
# OUTSIDE_TARGET and PROBE_IMAGE.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"

# Keycloak's egress: a Pod with Keycloak's labels reaches DNS and its Postgres only; one without them is free.
keycloak_labels="$(kubectl --namespace "$EGRESS_NAMESPACE" get networkpolicy keycloak-egress \
  -o jsonpath='{.spec.podSelector.matchLabels}')"
postgres_port="$(kubectl --namespace "$EGRESS_NAMESPACE" get service postgres -o jsonpath='{.spec.ports[0].port}')"
postgres_target="postgres.$EGRESS_NAMESPACE.svc.cluster.local:$postgres_port"
service_port="$(kubectl --namespace "${CLUSTER_SERVICE%/*}" get service "${CLUSTER_SERVICE#*/}" \
  -o jsonpath='{.spec.ports[0].port}')"
service_target="${CLUSTER_SERVICE#*/}.${CLUSTER_SERVICE%/*}.svc.cluster.local:$service_port"
targets=("$postgres_target" "$service_target" "$OUTSIDE_TARGET")
egress_probe "$EGRESS_NAMESPACE" keycloak-egress-probe "$keycloak_labels" "$postgres_target" "!$service_target" "!$OUTSIDE_TARGET"
[ "$probe_log" = "$postgres_target open"$'\n'"$service_target closed"$'\n'"$OUTSIDE_TARGET closed" ] ||
  fail "a Pod with Keycloak's labels $keycloak_labels does not reach exactly its Postgres"
egress_probe "$EGRESS_NAMESPACE" free-egress-probe '{}' "${targets[@]}"
[ "$probe_log" = "$postgres_target open"$'\n'"$service_target open"$'\n'"$OUTSIDE_TARGET open" ] ||
  fail "a Pod without Keycloak's labels does not reach every target, so the probe proves no policy"
echo "a Pod with Keycloak's labels resolves names and reaches its Postgres, neither $CLUSTER_SERVICE nor $OUTSIDE_TARGET"
