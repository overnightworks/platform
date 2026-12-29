#!/usr/bin/env bash
# Spec: PD-9. A cluster-free cell over personas' rendered manifests: the Postgres policy admits, in every rule, only pods
# of its own namespace; the runner's own egress policy names, in every rule, only cluster DNS, its Postgres and the
# LiteLLM front, and public-https is the one other policy whose egress holds its Pod, so the public internet is open to the
# runner only through that NetworkPolicy, whose one rule leaves out address ranges; and the weekly backup's prune keeps
# 4 weekly and 3 monthly copies.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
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

destinations="$(destinations_of personas <"$rendered")"
[ "$destinations" = '[["kube-system/kube-dns"],["-/postgres"],["litellm/litellm-front"]]' ] ||
  fail "the runner's egress reaches '$destinations', not exactly cluster DNS, Postgres and the LiteLLM front"
policies="$(egress_policies_of personas <"$rendered")"
[ "$policies" = $'personas\npublic-https' ] ||
  fail "the egress policies of the runner's Pod are '${policies//$'\n'/ }', not exactly its own and public-https"
outside="$(destinations_of public-https <"$rendered")"
[ "$outside" = '[["ipBlock-with-except"]]' ] ||
  fail "public-https reaches '$outside', not exactly address ranges that leave some out"
echo "the runner's egress reaches among the platform's pods only cluster DNS, its Postgres and the LiteLLM front, and the public internet only through public-https"

weekly_and_monthly="$(yq --no-doc -o=json -I=0 'select(.kind == "Schedule" and .metadata.name == "postgres") | .spec.prune.retention | pick(["keepWeekly", "keepMonthly"])' "$rendered")"
[ "$weekly_and_monthly" = '{"keepWeekly":4,"keepMonthly":3}' ] ||
  fail "the prune keeps weekly and monthly '$weekly_and_monthly', not 4 weekly and 3 monthly copies"
echo "the weekly backup's prune keeps 4 weekly and 3 monthly copies"
