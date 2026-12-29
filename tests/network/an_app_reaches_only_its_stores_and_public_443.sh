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
# The ranges the NetworkPolicy public-https, which a Pod takes by its label, must exclude on port 443: the private ranges,
# the shared (carrier-grade NAT) range, loopback and the link-local range, where the node, the PC's network and the cloud's
# metadata service sit.
refused_ranges=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16)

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
# Pod Security restricted admits the sysctl that lets uid 65534 bind 443.
IMAGE="$PROBE_IMAGE" yq --null-input '
  {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "private-listener"},
   "spec": {"automountServiceAccountToken": false,
     "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"},
       "sysctls": [{"name": "net.ipv4.ip_unprivileged_port_start", "value": "0"}]},
     "containers": [{"name": "listener", "image": strenv(IMAGE),
       "command": ["sh", "-c", "while true; do nc -l -p 443 >/dev/null 2>&1; done"],
       "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
  kubectl --namespace "$app" create -f -
kubectl --namespace "$app" wait pod/private-listener --for=condition=Ready --timeout=2m
listener_target="$(kubectl --namespace "$app" get pod private-listener -o jsonpath='{.status.podIP}'):443"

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

# The listener covers the private range the Pods sit in; the policies themselves hold the rest of the ranges: every rule
# of any policy in the namespace that opens the internet excludes each.
rules="$(kubectl --namespace "$app" get networkpolicy -o json |
  jq --compact-output '[.items[].spec.egress[]?.to[]?.ipBlock | select(.cidr == "0.0.0.0/0") | (.except // [])]')"
for range in "${refused_ranges[@]}"; do
  jq --exit-status --arg range "$range" 'length > 0 and all(.[]; index($range))' <<<"$rules" >/dev/null ||
    fail "a rule of a policy for the internet does not exclude $range: $rules"
done
echo "the egress to the internet that $app's pod takes excludes ${refused_ranges[*]}"
