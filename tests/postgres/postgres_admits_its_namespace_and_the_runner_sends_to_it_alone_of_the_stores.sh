#!/usr/bin/env bash
# Spec: PD-9. A cluster-free cell over personas' rendered manifests: the Postgres policy admits, in every rule, only pods
# of its own namespace; the runner's egress policy names, in every rule, among the platform's pods only cluster DNS, its
# Postgres and the LiteLLM front, and its address ranges outside leave out the cluster's own networks; and the weekly
# backup's prune keeps 4 weekly and 3 monthly copies.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
yq() { mise exec -- yq "$@"; }

rendered="$(mktemp)"
trap 'rm -f "$rendered"' EXIT
mise exec -- kubectl kustomize apps/personas >"$rendered"

# One entry per rule, so a rule without `from` or `to`, which leaves its side open, shows as null and differs.
ingress_sources="$(yq --no-doc -o=json -I=0 'select(.kind == "NetworkPolicy" and .metadata.name == "postgres") | .spec.ingress | map(.from)' "$rendered")"
[ "$ingress_sources" = '[[{"podSelector":{}}]]' ] ||
  fail "the Postgres policy admits '$ingress_sources', not exactly the pods of its own namespace in one rule"
echo "the Postgres policy admits the pods of its own namespace and no other source"

# Each rule's destinations as namespace/pod label values, or ipBlock-with-except; a rule without `to` shows as an empty list.
destination='if has("ipBlock") then (if (.ipBlock.except // []) | length > 0 then "ipBlock-with-except" else "ipBlock-without-except" end) else (.namespaceSelector.matchLabels["kubernetes.io/metadata.name"] // "-") + "/" + ((.podSelector.matchLabels // {}) | to_entries | .[0].value // "-") end'
destinations="$(yq --no-doc -o=json -I=0 "select(.kind == \"NetworkPolicy\" and .metadata.name == \"personas\") | .spec.egress | map(.to | map($destination))" "$rendered")"
[ "$destinations" = '[["kube-system/kube-dns"],["-/postgres"],["litellm/litellm-front"],["ipBlock-with-except"]]' ] ||
  fail "the runner's egress reaches '$destinations', not exactly cluster DNS, Postgres, the LiteLLM front and address ranges excepting the cluster's own networks"
echo "the runner's egress reaches among the platform's pods only cluster DNS, its Postgres and the LiteLLM front"

weekly_and_monthly="$(yq --no-doc -o=json -I=0 'select(.kind == "Schedule" and .metadata.name == "postgres") | .spec.prune.retention | pick(["keepWeekly", "keepMonthly"])' "$rendered")"
[ "$weekly_and_monthly" = '{"keepWeekly":4,"keepMonthly":3}' ] ||
  fail "the prune keeps weekly and monthly '$weekly_and_monthly', not 4 weekly and 3 monthly copies"
echo "the weekly backup's prune keeps 4 weekly and 3 monthly copies"
