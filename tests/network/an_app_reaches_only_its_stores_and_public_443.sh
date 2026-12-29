#!/usr/bin/env bash
# an_app_reaches_only_its_stores_and_public_443.sh <app> <store>...: a Pod with the labels of the app's Pod template
# reaches each store, a Service of the app's namespace, $OUTSIDE_TARGET and every public name of the tunnel on 443, which
# the part's stand-in answers, and neither the node, the API server nor a Pod address on 443. The app names its namespace,
# its Deployment and its Kustomization. Run from the repository root.
set -euo pipefail
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
# shellcheck source=applied_app_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/applied_app_pod.sh"
app="${1:?the app}"
shift
stores=("$@")

cleanup() {
  local cell_status=$?
  delete_object --namespace "$app" delete pod private-listener "$app-egress-probe" free-egress-probe --ignore-not-found --wait --timeout=2m
  end_deletions "$cell_status"
}
trap cleanup EXIT

applied_app_pod "$app"

# Where a Pod beside the node's own services could reach: the node's address and its kubelet's port, which listens on
# every interface, and the API server's Service, which sits in the private range. Neither listens on 443, the only port
# the rule for the internet opens, so a listener of its own on 443 at a Pod address, which the cluster's range puts
# inside an excepted range, is what shows that the exception holds: only the exception can refuse it.
node_address="$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')"
node_port="$(kubectl get nodes -o jsonpath='{.items[0].status.daemonEndpoints.kubeletEndpoint.Port}')"
api_address="$(kubectl --namespace default get service kubernetes -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}')"
store_targets=()
for store in "${stores[@]}"; do
  store_targets+=("$store.$app.svc.cluster.local:$(kubectl --namespace "$app" get service "$store" -o jsonpath='{.spec.ports[0].port}')")
done
node_target="$node_address:$node_port"
private_listener "$app"

# A Pod with the app's labels reaches its stores and the public internet on 443, which its label for the policy
# public-https opens, and neither the node, the API server nor the listener; one without them reaches all of these, so
# the probe proves the policies. The labels are the template's, which a Deployment at 0 replicas holds too, and which
# lack the hash a ReplicaSet would adopt the probe Pod by.
app_labels="$(kubectl --namespace "$app" get deployment "$app" -o jsonpath='{.spec.template.metadata.labels}')"
public_names="$("$(dirname "${BASH_SOURCE[0]}")/../flux/public_names.sh" --hostnames | sed 's/$/:443/')"
mapfile -t public_targets <<<"$public_names"
open_targets=("${store_targets[@]}" "$OUTSIDE_TARGET" "${public_targets[@]}")
closed_targets=("$node_target" "$api_address" "$listener_target")
targets=("${open_targets[@]}" "${closed_targets[@]}")
egress_probe "$app" "$app-egress-probe" "$app_labels" "${open_targets[@]}" "${closed_targets[@]/#/!}"
[ "$probe_log" = "$(printf '%s open\n' "${open_targets[@]}" && printf '%s closed\n' "${closed_targets[@]}")" ] ||
  fail "a Pod with $app's labels $app_labels does not reach exactly ${open_targets[*]}"
egress_probe "$app" free-egress-probe '{}' "${targets[@]}"
[ "$probe_log" = "$(printf '%s open\n' "${targets[@]}")" ] ||
  fail "a Pod without $app's labels does not reach every target, so the probe proves no policy"
echo "a Pod with $app's labels reaches ${open_targets[*]}, neither the node at $node_target, the API server at $api_address nor the listener at $listener_target"

# The listener covers the private range the Pods sit in; the policies themselves hold the rest of the ranges.
internet_rules_exclude_the_refused_ranges "$app"
