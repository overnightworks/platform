#!/usr/bin/env bash
# Spec: PD-9. A cluster-free cell over the committed manifests: the Postgres policy admits only pods of its own
# namespace, and the runner's egress policy names, among the platform's pods, only cluster DNS, its Postgres and the
# LiteLLM front, and its address ranges outside leave out the cluster's own networks.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
yq() { mise exec -- yq "$@"; }

ingress_sources="$(yq --no-doc -o=json -I=0 'select(.kind == "NetworkPolicy" and .metadata.name == "postgres") | .spec.ingress[].from[]' infrastructure/postgres/postgres.yaml)"
[ "$ingress_sources" = '{"podSelector":{}}' ] ||
  fail "the Postgres policy admits '$ingress_sources', not only the pods of its own namespace"
echo "the Postgres policy admits the pods of its own namespace and no other source"

policy='select(.kind == "NetworkPolicy" and .metadata.name == "personas") | .spec.egress[]'
pod_destinations="$(yq --no-doc -o=json -I=0 "$policy | .to[] | select(has(\"podSelector\")) | (.podSelector.matchLabels | to_entries | .[0].value)" apps/personas/personas.yaml | paste -sd' ')"
[ "$pod_destinations" = '"kube-dns" "postgres" "litellm-front"' ] ||
  fail "the runner's egress names the pods '$pod_destinations', not exactly cluster DNS, Postgres and the LiteLLM front"
open_ranges="$(yq --no-doc "$policy | .to[] | select(has(\"ipBlock\")) | select((.ipBlock.except // []) | length == 0) | .ipBlock.cidr" apps/personas/personas.yaml)"
[ -z "$open_ranges" ] || fail "the runner's egress opens '$open_ranges' without excepting the cluster's own networks"
echo "the runner's egress reaches among the platform's pods only cluster DNS, its Postgres and the LiteLLM front"
