#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# The ranges board's egress to port 443 must exclude: the private ranges, the shared (carrier-grade NAT) range, loopback
# and the link-local range, where the node, the PC's network and the cloud's metadata service sit.
refused_ranges=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16)

cleanup() {
  local cell_status=$?
  delete_object --namespace "$BOARD_NAMESPACE" delete pod board-egress-probe free-egress-probe --ignore-not-found --wait --timeout=2m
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
# password file, and its image is pulled by the kubelet with the Secret the Deployment names, which no container sees.
holdings="$(jq --raw-output '.items[0].spec
  | [(.volumes[] | select(.projected != null or (.secret != null and .secret.secretName != "postgres")) | "volume " + .name),
     ((.containers + .initContainers)[] | (.env // [])[] | select(.valueFrom) | "env " + .name),
     ((.containers + .initContainers)[] | select(.envFrom) | "envFrom " + .name),
     (select(.automountServiceAccountToken != false) | "automountServiceAccountToken")] | .[]' <<<"$pod_json")"
[ -z "$holdings" ] || fail "board's pod holds a credential beyond its Postgres' password file: $holdings"
echo "board's pod mounts no service-account token and reads no Secret but its Postgres' password file"

# egress_probe <name> <labels as JSON> <target>...: a Pod with the labels tries each target for up to a minute, since a
# fresh Pod can be refused until the NetworkPolicy controller admits its address, and reports a target closed only when
# the last try failed too; sets probe_log to one line per target.
egress_probe() {
  local name="$1" labels="$2"
  shift 2
  NAME="$name" LABELS="$labels" IMAGE="$PROBE_IMAGE" TARGETS="$*" yq --null-input '
    {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": strenv(NAME), "labels": (strenv(LABELS) | from_yaml)},
     "spec": {"restartPolicy": "Never", "automountServiceAccountToken": false,
       "securityContext": {"runAsNonRoot": true, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"}},
       "containers": [{"name": "probe", "image": strenv(IMAGE),
         "command": ["sh", "-c", "for target; do state=closed; for try in 1 2 3 4 5 6 7 8 9 10 11 12; do if nc -z -w 2 \"${target%:*}\" \"${target##*:}\" 2>/dev/null; then state=open; break; fi; sleep 3; done; echo \"$target $state\"; done", "sh"] + (strenv(TARGETS) | split(" ")),
         "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}}}]}}' |
    kubectl --namespace "$BOARD_NAMESPACE" create -f -
  kubectl --namespace "$BOARD_NAMESPACE" wait "pod/$name" --for=jsonpath='{.status.phase}'=Succeeded --timeout=5m
  probe_log="$(kubectl --namespace "$BOARD_NAMESPACE" logs "pod/$name")"
  printf '%s\n' "$probe_log"
  kubectl --namespace "$BOARD_NAMESPACE" delete pod "$name" --wait --timeout=2m
}

# Where a Pod beside the node's own services could reach: the node's address and its kubelet's port, which listens on
# every interface, and the API server's Service, which sits in the private range.
node_address="$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')"
node_port="$(kubectl get nodes -o jsonpath='{.items[0].status.daemonEndpoints.kubeletEndpoint.Port}')"
api_address="$(kubectl --namespace default get service kubernetes -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}')"
postgres_target="postgres.$BOARD_NAMESPACE.svc.cluster.local:$(kubectl --namespace "$BOARD_NAMESPACE" get service postgres -o jsonpath='{.spec.ports[0].port}')"
node_target="$node_address:$node_port"

# A Pod with board's labels reaches its Postgres and the public internet on 443, and neither the node nor the API
# server; one without them reaches all four, so the probe proves the policy.
board_labels="$(kubectl --namespace "$BOARD_NAMESPACE" get networkpolicy board -o jsonpath='{.spec.podSelector.matchLabels}')"
egress_probe board-egress-probe "$board_labels" "$postgres_target" "$OUTSIDE_TARGET" "$node_target" "$api_address"
[ "$probe_log" = "$postgres_target open"$'\n'"$OUTSIDE_TARGET open"$'\n'"$node_target closed"$'\n'"$api_address closed" ] ||
  fail "a Pod with board's labels $board_labels does not reach exactly its Postgres and $OUTSIDE_TARGET"
egress_probe free-egress-probe '{}' "$postgres_target" "$OUTSIDE_TARGET" "$node_target" "$api_address"
[ "$probe_log" = "$postgres_target open"$'\n'"$OUTSIDE_TARGET open"$'\n'"$node_target open"$'\n'"$api_address open" ] ||
  fail "a Pod without board's labels does not reach every target, so the probe proves no policy"
echo "a Pod with board's labels reaches its Postgres and $OUTSIDE_TARGET, neither the node at $node_target nor the API server at $api_address"

# Only the two targets above have a listener the probe can find, so the policy itself holds the rest of the ranges: its
# rule for port 443 excludes each.
excluded="$(kubectl --namespace "$BOARD_NAMESPACE" get networkpolicy board -o json |
  jq --compact-output '[.spec.egress[].to[]?.ipBlock | select(.cidr == "0.0.0.0/0") | .except[]] | unique')"
for range in "${refused_ranges[@]}"; do
  jq --exit-status --arg range "$range" 'index($range)' <<<"$excluded" >/dev/null ||
    fail "board's egress rule for the internet does not exclude $range: $excluded"
done
echo "board's egress to the internet excludes ${refused_ranges[*]}"
