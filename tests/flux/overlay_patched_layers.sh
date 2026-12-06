#!/usr/bin/env bash
# Each layer that the applied root patches to carry spec.patches of its own, as "<name> <file>" lines: the layers whose
# Deployments, Jobs and DaemonSets the job's overlay changes (tests/flux/reconcile_the_candidate_tree.sh), which the cells
# of the whole tree compare with their committed build, and the file of clusters/pc that commits the layer's Kustomization.
# Needs kubectl on the cluster, after the reconcile, and the working directory at the repository root. It fails where a
# layer's Kustomization is not committed in exactly one file.
set -euo pipefail
layers="$(kubectl --namespace flux-system get kustomization flux-system -o yaml |
  yq '.spec.patches[] | select(.target.kind == "Kustomization" and ((.patch | from_yaml | tag) == "!!seq"))
    | select(.patch | from_yaml | map(select(.path == "/spec/patches")) | length > 0) | .target.name')"
while IFS= read -r layer; do
  [ -n "$layer" ] || continue
  files="$(LAYER="$layer" yq --no-doc 'select(.kind == "Kustomization" and .metadata.name == strenv(LAYER)) | filename' clusters/pc/*.yaml)"
  { [ -n "$files" ] && [ "$(wc -l <<<"$files")" -eq 1 ]; } ||
    { echo "the layer $layer is not one Kustomization of exactly one file of clusters/pc: '${files//$'\n'/ }'" >&2 && exit 1; }
  echo "$layer $files"
done <<<"$layers"
