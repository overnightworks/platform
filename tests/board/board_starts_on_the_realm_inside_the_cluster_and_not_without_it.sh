#!/usr/bin/env bash
# board reads its issuer's discovery at start. Inside the cluster the issuer's host answers the tunnel stand-in
# (tests/flux/tunnel_stand_in.yaml), whose certificate board's container trusts through SSL_CERT_DIR beside its image's own
# trust; the stand-in forwards to Traefik, which routes the realm to Keycloak. board turns Ready with the stand-in and does
# not without it, so the public name is no fallback.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
public_names="$(dirname "${BASH_SOURCE[0]}")/../flux/public_names.sh"
probe_name=board-realm-probe
read -r stand_in_namespace stand_in < <("$public_names" --stand-in-deployment)
stand_in_label="$("$public_names" --stand-in-label)"
stand_in_dns="$("$public_names" --stand-in)"
stand_in_replicas="$(kubectl --namespace "$stand_in_namespace" get deployment "$stand_in" -o jsonpath='{.spec.replicas}')"

# Whatever ran, the stand-in runs again and board is Available when the cell ends, so a later step starts from both.
cleanup() {
  local cell_status=$?
  delete_object --namespace "$BOARD_NAMESPACE" delete pod "$probe_name" --ignore-not-found --wait --timeout=2m
  kubectl --namespace "$stand_in_namespace" scale deployment "$stand_in" --replicas="$stand_in_replicas" ||
    { echo "::error::the stand-in was not scaled back to $stand_in_replicas"; cell_status=1; }
  kubectl --namespace "$stand_in_namespace" wait deployment "$stand_in" --for=condition=Available --timeout=3m ||
    { echo "::error::the stand-in is not Available"; cell_status=1; }
  kubectl --namespace "$BOARD_NAMESPACE" wait deployment/board --for=condition=Available --timeout=5m ||
    { echo "::error::board is not Available"; cell_status=1; }
  end_deletions "$cell_status"
}
trap cleanup EXIT

kubectl --namespace "$BOARD_NAMESPACE" wait deployment/board --for=condition=Available --timeout=5m

# The issuer is board's own setting, and it names Keycloak's public origin, which is one of the tunnel's names.
board_json="$(kubectl --namespace "$BOARD_NAMESPACE" get deployment board -o json)"
issuer="$(jq --raw-output '.spec.template.spec.containers[] | select(.name == "board") | .env[] | select(.name == "BOARD_OIDC_ISSUER") | .value' <<<"$board_json")"
origin="$(kubectl --namespace "$KEYCLOAK_NAMESPACE" get deployment keycloak -o json |
  jq --raw-output '.spec.template.spec.containers[] | select(.name == "keycloak") | .env[] | select(.name == "KC_HOSTNAME") | .value')"
[[ $issuer == "$origin/"* ]] || fail "board's issuer '$issuer' does not start with Keycloak's origin '$origin/'"
issuer_host="${origin#https://}"
# The names are read whole first: grep -q ends at its match and would fail the pipe by SIGPIPE under pipefail.
tunnel_hostnames="$("$public_names" --hostnames)"
grep -qxF "$issuer_host" <<<"$tunnel_hostnames" || fail "Keycloak's host $issuer_host is no hostname of the tunnel's ingress"
trust_directory="$(jq --raw-output '.spec.template.spec.containers[] | select(.name == "board") | .env[] | select(.name == "SSL_CERT_DIR") | .value' <<<"$board_json")"
[ -n "$trust_directory" ] || fail "board's container carries no SSL_CERT_DIR"
echo "board's issuer $issuer is on the tunnel's name $issuer_host"

# A Pod of board's image with board's labels and the authority mounted resolves the issuer's host and reads the discovery
# document, which the stand-in forwards to the real realm. The first connections of a fresh Pod can be refused until the
# network policy admits its address, so each step tries again.
probe_script='
import json, os, socket, ssl, time, urllib.request
host, issuer = os.environ["ISSUER_HOST"], os.environ["ISSUER"]
context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
context.load_verify_locations(capath=os.environ["TRUST_DIRECTORY"])
for attempt in range(12):
    try:
        addresses = sorted({info[4][0] for info in socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)})
        with urllib.request.urlopen(issuer + "/.well-known/openid-configuration", context=context, timeout=10) as response:
            print("addresses", *addresses)
            print("status", response.status, json.load(response)["issuer"])
        break
    except OSError as error:
        print("attempt", attempt, error)
        time.sleep(5)
'
pod_json="$(kubectl --namespace "$BOARD_NAMESPACE" get pods --selector app.kubernetes.io/name=board -o json)"
[ "$(jq '.items | length' <<<"$pod_json")" = 1 ] || fail "board has not exactly one pod"
jq --arg name "$probe_name" --arg script "$probe_script" --arg host "$issuer_host" --arg issuer "$issuer" \
  --arg directory "$trust_directory" --arg authority "$TUNNEL_STAND_IN_AUTHORITY" '
  .items[0] | {apiVersion: "v1", kind: "Pod",
    metadata: {name: $name, labels: (.metadata.labels | del(.["pod-template-hash"]))},
    spec: (.spec | {automountServiceAccountToken, enableServiceLinks, imagePullSecrets, securityContext, restartPolicy: "Never",
      containers: [.containers[] | select(.name == "board") | {name: "probe", image, securityContext, resources,
        command: ["python3", "-c", $script],
        env: [{name: "ISSUER_HOST", value: $host}, {name: "ISSUER", value: $issuer}, {name: "TRUST_DIRECTORY", value: $directory}],
        volumeMounts: [{name: "authority", mountPath: $directory, readOnly: true}]}],
      volumes: [{name: "authority", configMap: {name: $authority}}]})}' <<<"$pod_json" |
  kubectl --namespace "$BOARD_NAMESPACE" create -f -
kubectl --namespace "$BOARD_NAMESPACE" wait "pod/$probe_name" --for=jsonpath='{.status.phase}'=Succeeded --timeout=3m
probe_log="$(kubectl --namespace "$BOARD_NAMESPACE" logs "pod/$probe_name")"
printf '%s\n' "$probe_log"
stand_in_address="$(kubectl --namespace "$stand_in_namespace" get service "${stand_in_dns%%.*}" -o jsonpath='{.spec.clusterIP}')"
[ "$(grep '^addresses ' <<<"$probe_log")" = "addresses $stand_in_address" ] ||
  fail "$issuer_host did not answer exactly the stand-in's address $stand_in_address: $(grep '^addresses ' <<<"$probe_log")"
[ "$(grep '^status ' <<<"$probe_log")" = "status 200 $issuer" ] ||
  fail "the discovery document is not the realm's with the issuer $issuer: $(grep '^status ' <<<"$probe_log")"
echo "$issuer_host answers the stand-in at $stand_in_address and its discovery names $issuer"
kubectl --namespace "$BOARD_NAMESPACE" delete pod "$probe_name" --wait --timeout=2m

# SSL_CERT_DIR replaces the default directory only: the default context in board's container still verifies a public host
# through the image's own bundle.
kubectl --namespace "$BOARD_NAMESPACE" exec deployment/board -c board -- python3 -c '
import socket, ssl, sys
host, port = sys.argv[1].rsplit(":", 1)
with ssl.create_default_context().wrap_socket(socket.create_connection((host, int(port)), timeout=20), server_hostname=host) as tls:
    print("verified", host, tls.version())' "$OUTSIDE_TARGET"

# Without the stand-in the new pod fails its discovery and is never Ready; with it back the next start succeeds.
kubectl --namespace "$stand_in_namespace" scale deployment "$stand_in" --replicas=0
kubectl --namespace "$stand_in_namespace" wait --for=delete pod --selector "$stand_in_label" --timeout=2m
kubectl --namespace "$BOARD_NAMESPACE" delete pod --selector app.kubernetes.io/name=board --wait --timeout=2m
board_has_failed_and_was_never_ready() {
  local pods
  pods="$(kubectl --namespace "$BOARD_NAMESPACE" get pods --selector app.kubernetes.io/name=board -o json)"
  [ "$(jq '[.items[].status.containerStatuses[]? | select(.name == "board" and .ready)] | length' <<<"$pods")" = 0 ] ||
    fail "board was Ready without the stand-in"
  jq --exit-status '[.items[].status.containerStatuses[]? | select(.name == "board")
    | (.lastState.terminated // .state.terminated // empty) | select(.exitCode != 0)] | length > 0' <<<"$pods" >/dev/null
}
until_true 300 "board's container ended non-zero without the stand-in" board_has_failed_and_was_never_ready
echo "board's container ended non-zero without the stand-in and was never Ready"
kubectl --namespace "$stand_in_namespace" scale deployment "$stand_in" --replicas="$stand_in_replicas"
kubectl --namespace "$stand_in_namespace" wait deployment "$stand_in" --for=condition=Available --timeout=3m
kubectl --namespace "$BOARD_NAMESPACE" wait deployment/board --for=condition=Available --timeout=3m
echo "board is Available again with the stand-in"
