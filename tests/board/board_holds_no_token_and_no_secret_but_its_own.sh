#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../network/applied_app_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../network/applied_app_pod.sh"

applied_app_pod board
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
