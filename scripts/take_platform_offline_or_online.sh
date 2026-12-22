#!/usr/bin/env bash
# `mise run offline` and `mise run online`: the platform's stop. Every public name of the platform reaches the internet
# through the one Deployment cloudflared, so with it at 0 none answers, while Traefik, the apps, Keycloak and the
# databases keep running. The operator, or an agent on his word, runs them (docs/runbooks/take-the-platform-offline.md).
# Offline suspends the Kustomization tunnel first, so that no reconcile scales cloudflared back, then scales it to 0 and
# ends its Pods. cloudflared unregisters its connections from the edge when SIGTERM arrives, so the edge sends no new
# request to it from then on and only requests in progress wait out its 30 second drain; the Pods are deleted with a
# one second grace period and the names are off at once. A repeated or interrupted offline ends the same way.
# Online clears the suspend, asks Flux to reconcile and waits until the controller handled that request and the
# Kustomization is Ready, which cloudflared grants only with an edge connection. Flux applies from the source
# controller's stored artifact and the image sits in the node's cache by its digest, so neither command reads GitHub or
# the registry. A repeated online reconciles and returns.
# Usage: scripts/take_platform_offline_or_online.sh <offline|online>
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
verb="${1:?usage: take_platform_offline_or_online.sh <offline|online>}"
fail() { echo "$verb: $1; $2" >&2; exit 1; }
# shellcheck source=flux_layer.sh
source "$(dirname "${BASH_SOURCE[0]}")/flux_layer.sh"

layer=tunnel
tunnel_namespace=cloudflared
tunnel_deployment=cloudflared
tunnel_selector="app.kubernetes.io/name=cloudflared"
wait_seconds="${PLATFORM_OFFLINE_WAIT_SECONDS:-300}"
poll_seconds="${PLATFORM_OFFLINE_POLL_SECONDS:-3}"
way_back="it is safe to run it again"

tunnel_pods_gone() {
  [ -z "$(kubectl --namespace "$tunnel_namespace" get pod --selector "$tunnel_selector" --output name)" ]
}
offline() {
  kubectl --namespace "$flux_namespace" get kustomization "$layer" >/dev/null ||
    fail "the Kustomization $layer cannot be read; nothing changed" "$way_back"
  suspend true
  kubectl --namespace "$tunnel_namespace" scale deployment "$tunnel_deployment" --replicas=0 >/dev/null
  kubectl --namespace "$tunnel_namespace" delete pod --selector "$tunnel_selector" --grace-period=1 --wait=false >/dev/null
  wait_until "the cloudflared Pods being gone" tunnel_pods_gone
  echo "offline: every public name of the platform is off the internet and the apps keep running; mise run online brings them back (done in $SECONDS seconds)"
}

online() {
  resume_layer
  wait_until "$layer being Ready" layer_ready
  echo "online: every public name of the platform answers again (done in $SECONDS seconds)"
}

case "$verb" in
  offline) offline ;;
  online) online ;;
  *) echo "take_platform_offline_or_online.sh: unknown verb '$verb'; use offline or online" >&2; exit 2 ;;
esac
