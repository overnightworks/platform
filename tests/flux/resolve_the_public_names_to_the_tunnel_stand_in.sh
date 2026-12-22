#!/usr/bin/env bash
# Run in every part, right after the cluster exists: the cluster's DNS answers each public name of the tunnel's ingress
# lines (tests/flux/public_names.sh) with the tunnel stand-in's Service, so that no lookup of one leaves the cluster.
# Where the part runs no stand-in the names answer NXDOMAIN. k3s imports the keys of the ConfigMap coredns-custom that end
# in .override into its server block; CoreDNS reads them at its start.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
public_names="$(dirname "${BASH_SOURCE[0]}")/public_names.sh"
stand_in="$("$public_names" --stand-in)"
rewrites=""
while read -r hostname; do
  rewrites+="rewrite name exact $hostname $stand_in answer auto"$'\n'
done < <("$public_names" --hostnames)
[ -n "$rewrites" ] || fail "the tunnel's ingress lines hold no hostname"
kubectl --namespace kube-system create configmap coredns-custom --from-literal=tunnel-stand-in.override="$rewrites"
kubectl --namespace kube-system rollout restart deployment/coredns
kubectl --namespace kube-system rollout status deployment/coredns --timeout=2m
echo "the cluster's DNS answers $(wc -l <<<"${rewrites%$'\n'}") public names with $stand_in"
