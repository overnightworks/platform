#!/usr/bin/env bash
# Proves the Component infrastructure/network/unrouted-before-stop on a stand-in of skat, whose pods close their port at
# SIGTERM, end their streams and live on for a fixed time. Two Deployments of two pods of skat's image run beside skat,
# each behind its own Ingress with skat's sticky cookie: one with today's shape of a pause and no Component, whose
# reopened stream and POSTs must get a 502 in a rollout, and one that includes the Component, whose client must get no
# failed request. Needs TUNNEL_NAMESPACE.
set -Eeuo pipefail
# A command that fails without a proof's own message still names itself, so no exit ends the cell silently.
trap 'echo "::error::the command \`$BASH_COMMAND\` ended with a failure at line $LINENO"' ERR
# shellcheck source=cookie_holders.sh
source "$(dirname "${BASH_SOURCE[0]}")/cookie_holders.sh"

today=rollout-today
routed=rollout-routed
work="$(mktemp -d)"
cleanup() {
  local cell_status=$?
  delete_holders
  [ ! -e "$work/render.yaml" ] ||
    delete_object --namespace skat delete -f "$work/render.yaml" --ignore-not-found --wait --timeout=2m
  rm -rf "$work"
  end_deletions "$cell_status"
}
trap 'cleanup' EXIT

program="$(cat <<'PYTHON'
import signal
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

stopping = threading.Event()
ending_streams = threading.Event()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *arguments):
        pass

    def answer(self):
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_POST(self):
        self.answer()

    def do_GET(self):
        if self.path != "/stream":
            self.answer()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        while not ending_streams.is_set():
            self.wfile.write(b"beat\n")
            self.wfile.flush()
            ending_streams.wait(1)


server = ThreadingHTTPServer(("0.0.0.0", 8080), Handler)
signal.signal(signal.SIGTERM, lambda *_: stopping.set())
threading.Thread(target=server.serve_forever, daemon=True).start()
stopping.wait()
server.shutdown()
server.server_close()
ending_streams.set()
time.sleep(3)
PYTHON
)"

skat_container="$(kubectl --namespace skat get deployment skat -o json | jq '.spec.template.spec.containers[0]')"
image="$(jq --raw-output .image <<<"$skat_container")"
probe="$(jq --compact-output .readinessProbe <<<"$skat_container")"
annotations="$(kubectl --namespace skat get service skat -o json |
  jq --compact-output '.metadata.annotations | with_entries(select(.key | startswith("traefik.ingress.kubernetes.io/")))')"

# stand_in <name>: the Deployment, Service and Ingress of the stand-in of that name, whose host is <name>.invalid.
stand_in() {
  local manifest
  manifest="$(cat <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: "@NAME@"
  namespace: skat
spec:
  replicas: 2
  strategy:
    type: RollingUpdate
    rollingUpdate: {maxSurge: 1, maxUnavailable: 0}
  selector:
    matchLabels: {app: "@NAME@"}
  template:
    metadata:
      labels: {app: "@NAME@"}
    spec:
      automountServiceAccountToken: false
      enableServiceLinks: false
      imagePullSecrets:
        - name: ghcr-pull
      securityContext:
        runAsNonRoot: true
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: stand-in
          image: "@IMAGE@"
          command: [python, -c]
          ports:
            - {name: http, containerPort: 8080}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
---
apiVersion: v1
kind: Service
metadata:
  name: "@NAME@"
  namespace: skat
spec:
  selector: {app: "@NAME@"}
  ports:
    - {name: http, port: 8080, targetPort: http}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: "@NAME@"
  namespace: skat
spec:
  ingressClassName: traefik
  rules:
    - host: "@NAME@.invalid"
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: "@NAME@"
                port: {number: 8080}
YAML
)"
  manifest="${manifest//@NAME@/$1}"
  manifest="${manifest//@IMAGE@/$image}"
  PROGRAM="$program" PROBE="$probe" ANNOTATIONS="$annotations" yq '
    (select(.kind == "Deployment") | .spec.template.spec.containers[0]) |=
      (.args = [strenv(PROGRAM)] | .readinessProbe = (strenv(PROBE) | from_yaml))
    | (select(.kind == "Service") | .metadata.annotations) = (strenv(ANNOTATIONS) | from_yaml)' <<<"$manifest"
}

{
  stand_in "$today" |
    yq '(select(.kind == "Deployment") | .spec.template.spec.containers[0].lifecycle) = {"preStop": {"sleep": {"seconds": 5}}}'
  echo ---
  stand_in "$routed" |
    yq '(select(.kind == "Deployment") | .metadata.labels."hallucinai.de/unrouted-before-stop") = "true"'
} >"$work/stand-ins.yaml"
component="$(realpath --relative-to="$work" infrastructure/network/unrouted-before-stop)"
COMPONENT="$component" yq --null-input '{"apiVersion": "kustomize.config.k8s.io/v1beta1", "kind": "Kustomization",
  "resources": ["stand-ins.yaml"], "components": [strenv(COMPONENT)]}' >"$work/kustomization.yaml"
kubectl kustomize "$work" >"$work/render.yaml"
kubectl apply -f "$work/render.yaml"
for name in "$today" "$routed"; do
  kubectl --namespace skat wait "deployment/$name" --for=condition=Available --timeout=3m
done

for name in "$today" "$routed"; do
  holders_start "$name-holders" "$name.invalid" 2 / / /stream 0.2
done
for name in "$today" "$routed"; do holders_ready "$name-holders"; done
old_pods skat "app in ($today,$routed)"
for name in "$today" "$routed"; do kubectl --namespace skat rollout restart "deployment/$name"; done
for name in "$today" "$routed"; do kubectl --namespace skat rollout status "deployment/$name" --timeout=5m; done
await_old_pods_gone skat

holders_stop "$today-holders"
for kind in stream post; do
  grep -q " $kind 502$" <<<"$holders_lines" ||
    fail "with today's shape no $kind request got a 502 in the rollout, so the stand-in proves nothing"
done
echo "with today's shape the reopened stream and the POSTs got a 502"

holders_stop "$routed-holders"
holders_fail_no_request "$routed-holders" 2 200 200
for holder in 0 1; do
  statuses="$(awk -v holder="$holder" '$2 == holder && $3 == "stream" { print $4 }' <<<"$holders_log")"
  [ "$(wc -l <<<"$statuses")" -ge 2 ] || fail "the stream of holder $holder was never reopened"
  ! grep -qvx 200 <<<"$statuses" ||
    fail "the stream of holder $holder did not reopen at the first try: $(tr '\n' ' ' <<<"$statuses")"
done
echo "with the Component each stream reopened at the first try"
