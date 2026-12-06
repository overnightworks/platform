#!/usr/bin/env bash
# The one list of host paths the platform owns, so that no deletion on the PC touches them. The live cluster is the
# source, as it holds what the manifests, platform-secrets and the PC overlay add: every PersistentVolume's hostPath
# and local path, every Pod's hostPath volume, and the local-path provisioner's storage roots; beside them the stores
# the PC keeps outside the cluster, k3s's data directory and ~/.local/share/platform.
# stdout: absolute paths, one per line, sorted and unique, nothing else. Any failed read, relative path or empty
# cluster exits non-zero with the reason on stderr and prints nothing.
# Usage: scripts/host_paths.sh
set -euo pipefail

fail() { echo "host:paths: $1" >&2; exit 1; }

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
k3s_config="$(dirname "${BASH_SOURCE[0]}")/../host/k3s/config.yaml"
readonly k3s_config
readonly k3s_default_data_dir=/var/lib/rancher/k3s
readonly provisioner_namespace=local-path-storage
readonly provisioner_config=local-path-config

persistent_volumes="$(kubectl get persistentvolumes -o json)" || fail "kubectl could not read the PersistentVolumes"
pods="$(kubectl get pods --all-namespaces -o json)" || fail "kubectl could not read the Pods"
provisioner="$(kubectl get configmap "$provisioner_config" --namespace "$provisioner_namespace" -o json)" ||
  fail "kubectl could not read the ConfigMap $provisioner_namespace/$provisioner_config"

[ "$(yq '.items | length' <<<"$persistent_volumes")" -gt 0 ] || [ "$(yq '.items | length' <<<"$pods")" -gt 0 ] ||
  fail "the cluster lists no PersistentVolume and no Pod, so it is not the PC's"

volume_paths="$(yq '.items[].spec | (.hostPath.path, .local.path) | select(. != null)' <<<"$persistent_volumes")" ||
  fail "the PersistentVolumes are unreadable"
pod_paths="$(yq '.items[].spec.volumes[].hostPath.path | select(. != null)' <<<"$pods")" ||
  fail "the Pods are unreadable"
provisioner_paths="$(yq --exit-status '.data["config.json"] | from_json | .nodePathMap[].paths[]' <<<"$provisioner")" ||
  fail "the ConfigMap $provisioner_namespace/$provisioner_config holds no nodePathMap"

[ -r "$k3s_config" ] || fail "$k3s_config is unreadable"
data_dir="$(sed -n 's/^data-dir:[[:space:]]*"\{0,1\}\([^"#[:space:]]*\)"\{0,1\}[[:space:]]*\(#.*\)\{0,1\}$/\1/p' "$k3s_config")"
[ -n "$data_dir" ] || data_dir="$k3s_default_data_dir"

paths="$(printf '%s\n' "$volume_paths" "$pod_paths" "$provisioner_paths" "$data_dir" "$HOME/.local/share/platform" |
  sed '/^$/d' | LC_ALL=C sort -u)"
while IFS= read -r path; do
  [[ "$path" == /* ]] || fail "a listed path is not absolute: $path"
done <<<"$paths"
printf '%s\n' "$paths"
