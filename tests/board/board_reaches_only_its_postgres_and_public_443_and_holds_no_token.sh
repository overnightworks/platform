#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
# The ranges the NetworkPolicy public-https, which board's pod and songmaker's anchor take, must exclude on port 443:
# the private ranges, the shared (carrier-grade NAT) range, loopback and the link-local range, where the node, the PC's
# network and the cloud's metadata service sit.
refused_ranges=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16)

cleanup() {
  local cell_status=$?
  delete_object --namespace "$BOARD_NAMESPACE" delete pod private-listener board-egress-probe free-egress-probe --ignore-not-found --wait --timeout=2m
  end_deletions "$cell_status"
}
trap cleanup EXIT

applied_revision="$(kubectl --namespace flux-system get kustomization board -o jsonpath='{.status.lastAppliedRevision}')"
[ "${applied_revision##*@sha1:}" = "$CANDIDATE_REVISION" ] ||
  fail "the Kustomization board applied '$applied_revision', not the candidate $CANDIDATE_REVISION"

# Board is Available with one Ready pod, so its init container migrated its database and serve found it at the head.
kubectl --namespace "$BOARD_NAMESPACE" wait deployment/board --for=condition=Available --timeout=5m
pod_json="$(kubectl --namespace "$BOARD_NAMESPACE" get pods --selector app.kubernetes.io/name=board -o json)"
[ "$(jq '.items | length' <<<"$pod_json")" = 1 ] || fail "board has not exactly one pod"
images="$(jq --raw-output '.items[0].spec | [.containers[].image, .initContainers[].image] | unique | .[]' <<<"$pod_json")"
[[ $images =~ ^ghcr[.]io/${GITHUB_REPOSITORY_OWNER,,}/board:[^[:space:]@]+@sha256:[0-9a-f]{64}$ ]] ||
  fail "board's containers run '$images', not one full app ref"
echo "board is Available with one Ready pod, every container at $images"

# The pod holds no forge credential and no service-account token: it mounts no token, reads no Secret but its Postgres'
# password file and its own sign-in secrets, and its image is pulled by the kubelet with the Secret the Deployment
# names, which no container sees.
holdings="$(jq --raw-output '.items[0].spec
  | [(.volumes[] | select(.projected != null or (.secret != null and (.secret.secretName | IN("postgres", "board") | not))) | "volume " + .name),
     ((.containers + .initContainers)[] | (.env // [])[] | select(.valueFrom) | "env " + .name),
     ((.containers + .initContainers)[] | select(.envFrom) | "envFrom " + .name),
     (select(.automountServiceAccountToken != false) | "automountServiceAccountToken")] | .[]' <<<"$pod_json")"
[ -z "$holdings" ] || fail "board's pod holds a credential beyond its Postgres' password file and its own sign-in secrets: $holdings"
echo "board's pod mounts no service-account token and reads no Secret but its Postgres' password file and its own sign-in secrets"

# Where a Pod beside the node's own services could reach: the node's address and its kubelet's port, which listens on
# every interface, and the API server's Service, which sits in the private range. Neither listens on 443, the only port
# the rule for the internet opens, so a listener of its own on 443 at a Pod address, which the cluster's range puts
# inside an excepted range, is what shows that the exception holds: only the exception can refuse it.
node_address="$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')"
node_port="$(kubectl get nodes -o jsonpath='{.items[0].status.daemonEndpoints.kubeletEndpoint.Port}')"
api_address="$(kubectl --namespace default get service kubernetes -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}')"
postgres_target="postgres.$BOARD_NAMESPACE.svc.cluster.local:$(kubectl --namespace "$BOARD_NAMESPACE" get service postgres -o jsonpath='{.spec.ports[0].port}')"
redis_target="redis.$BOARD_NAMESPACE.svc.cluster.local:$(kubectl --namespace "$BOARD_NAMESPACE" get service redis -o jsonpath='{.spec.ports[0].port}')"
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
  kubectl --namespace "$BOARD_NAMESPACE" create -f -
kubectl --namespace "$BOARD_NAMESPACE" wait pod/private-listener --for=condition=Ready --timeout=2m
listener_target="$(kubectl --namespace "$BOARD_NAMESPACE" get pod private-listener -o jsonpath='{.status.podIP}'):443"

# A Pod with board's labels reaches its Postgres, its Redis and the public internet on 443, which its label for the policy
# public-https opens, and neither the node, the API server nor the listener; one without them reaches all five, so the
# probe proves the policies.
# The ReplicaSet's hash label stays off: a Pod that carries it is adopted by board's ReplicaSet, which then deletes a pod.
board_labels="$(jq --compact-output '.items[0].metadata.labels | del(.["pod-template-hash"])' <<<"$pod_json")"
targets=("$postgres_target" "$redis_target" "$OUTSIDE_TARGET" "$node_target" "$api_address" "$listener_target")
egress_probe "$BOARD_NAMESPACE" board-egress-probe "$board_labels" "${targets[@]}"
[ "$probe_log" = "$postgres_target open"$'\n'"$redis_target open"$'\n'"$OUTSIDE_TARGET open"$'\n'"$node_target closed"$'\n'"$api_address closed"$'\n'"$listener_target closed" ] ||
  fail "a Pod with board's labels $board_labels does not reach exactly its Postgres, its Redis and $OUTSIDE_TARGET"
egress_probe "$BOARD_NAMESPACE" free-egress-probe '{}' "${targets[@]}"
[ "$probe_log" = "$postgres_target open"$'\n'"$redis_target open"$'\n'"$OUTSIDE_TARGET open"$'\n'"$node_target open"$'\n'"$api_address open"$'\n'"$listener_target open" ] ||
  fail "a Pod without board's labels does not reach every target, so the probe proves no policy"
echo "a Pod with board's labels reaches its Postgres, its Redis and $OUTSIDE_TARGET, neither the node at $node_target, the API server at $api_address nor the listener at $listener_target"

# The listener covers the private range the Pods sit in; the policies themselves hold the rest of the ranges: every rule
# of any policy in the namespace that opens the internet excludes each.
rules="$(kubectl --namespace "$BOARD_NAMESPACE" get networkpolicy -o json |
  jq --compact-output '[.items[].spec.egress[]?.to[]?.ipBlock | select(.cidr == "0.0.0.0/0") | (.except // [])]')"
for range in "${refused_ranges[@]}"; do
  jq --exit-status --arg range "$range" 'length > 0 and all(.[]; index($range))' <<<"$rules" >/dev/null ||
    fail "a rule of a policy for the internet does not exclude $range: $rules"
done
echo "the egress to the internet that board's pod takes excludes ${refused_ranges[*]}"
