#!/usr/bin/env bash
# The name of each Kustomization that the applied root patches to carry spec.patches of its own, one per line: the layers
# whose Deployments, Jobs and DaemonSets the job's overlay changes (tests/flux/reconcile_the_candidate_tree.sh), which
# the cells of the whole tree compare with their committed build. Needs kubectl on the cluster, after the reconcile.
set -euo pipefail
kubectl --namespace flux-system get kustomization flux-system -o yaml |
  yq '.spec.patches[] | select(.target.kind == "Kustomization" and ((.patch | from_yaml | tag) == "!!seq"))
    | select(.patch | from_yaml | map(select(.path == "/spec/patches")) | length > 0) | .target.name'
