#!/usr/bin/env bash
set -euo pipefail
# The job root is the PC's own clusters/pc/flux-system as a kustomize base, no file copied. The overlay adds
# only Flux's spec.patches on the root and the source's url and ref, which serve the run's candidate. The part
# CLUSTER_PART names applies its own layers and what they depend on (tests/flux/parts.yaml); the root's patches delete
# every other layer's Kustomization, and the part core deletes none. SPEECH_GPU_STAND_IN, when set, leaves speech's GPU
# Deployment at the count Git gives it instead of patching it to none: the cell that rolls it commits a CPU stand-in for
# it (tests/speech/a_gpu_release_keeps_a_ready_speech_pod_from_bridge_to_settle.sh). Where the part serves the public names
# (tests/flux/public_names.sh --serves), each container of an app layer that names one trusts the job's throwaway authority,
# which tests/flux/serve_the_public_names_from_the_tunnel_stand_in.sh makes. WITHOUT_TUNNEL_STAND_IN, when set, patches no
# container: the caller runs no stand-in, so the authority's ConfigMap would never exist (the fresh-machine test).
part_closure="$(dirname "${BASH_SOURCE[0]}")/part_closure.sh"
: "${CLUSTER_PART:?the part of the cluster job, one of tests/flux/parts.yaml}"
public_names="$(dirname "${BASH_SOURCE[0]}")/public_names.sh"
applied_layers="$("$part_closure" "$CLUSTER_PART")"
mapfile -t layers_outside_the_part < <(comm -13 <(printf '%s\n' "$applied_layers") <("$part_closure" --layers))
# emit_layer_patches <layer> <entries>: the root's patch that adds the entries as the layer's one spec.patches, since a
# second add of /spec/patches would replace the first.
emit_layer_patches() {
  cat <<YAML
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: $1}
            patch: |
              - op: add
                path: /spec/patches
                value:
$(sed 's/^/                  /' <<<"$2")
YAML
}
# The trust patch of one container of a Deployment: the authority's directory beside the image's own trust.
trust_entry() {
  local namespace="$1" name="$2" container="$3"
  cat <<YAML
- target: {group: apps, kind: Deployment, name: $name}
  patch: |
    apiVersion: apps/v1
    kind: Deployment
    metadata: {name: $name, namespace: $namespace}
    spec:
      template:
        spec:
          containers:
            - name: $container
              env:
                - {name: SSL_CERT_DIR, value: $TUNNEL_STAND_IN_TRUST_DIRECTORY}
              volumeMounts:
                - {name: $TUNNEL_STAND_IN_AUTHORITY, mountPath: $TUNNEL_STAND_IN_TRUST_DIRECTORY, readOnly: true}
          volumes:
            - name: $TUNNEL_STAND_IN_AUTHORITY
              configMap: {name: $TUNNEL_STAND_IN_AUTHORITY}
YAML
}
declare -A trust_entries_of_layer=()
if [ -z "${WITHOUT_TUNNEL_STAND_IN:-}" ] && [ "$("$public_names" --serves "$CLUSTER_PART")" = yes ]; then
  while read -r layer namespace name container; do
    trust_entries_of_layer[$layer]+="$(trust_entry "$namespace" "$name" "$container")"$'\n'
  done < <("$public_names" --containers "$CLUSTER_PART")
fi
overlay="$RUNNER_TEMP/candidate-root"
mkdir "$overlay"
printf 'resources:\n  - %s\n' "$(realpath --relative-to="$overlay" clusters/pc/flux-system)" \
  > "$overlay/kustomization.yaml"
cat >> "$overlay/kustomization.yaml" <<'YAML'
patches:
  - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: flux-system}
    patch: |
      - op: add
        path: /spec/patches
        value:
          # The committed self-Kustomization would replace this object and its patches.
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: flux-system}
            patch: |
              $patch: delete
              apiVersion: kustomize.toolkit.fluxcd.io/v1
              kind: Kustomization
              metadata: {name: flux-system, namespace: flux-system}
          # cloudflared's manifests apply, but no pod runs: its token is the PC's alone.
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: tunnel}
            patch: |
              - op: add
                path: /spec/patches
                value:
                  - target: {group: apps, kind: Deployment, name: cloudflared}
                    patch: |
                      - op: replace
                        path: /spec/replicas
                        value: 0
YAML
# k3d has no card: a pod of the acestep-worker would stay Pending on nvidia.com/gpu, and the Kustomization songmaker, which
# waits, would never turn Ready; the Deployment applies and runs no pod.
songmaker_entries="$(cat <<'YAML'
- target: {group: apps, kind: Deployment, name: acestep-worker}
  patch: |
    - op: replace
      path: /spec/replicas
      value: 0
YAML
)"
emit_layer_patches songmaker "$songmaker_entries"$'\n'"${trust_entries_of_layer[songmaker]-}" >> "$overlay/kustomization.yaml"
unset 'trust_entries_of_layer[songmaker]'
if [ -z "${SPEECH_GPU_STAND_IN:-}" ]; then
  cat >> "$overlay/kustomization.yaml" <<'YAML'
          # k3d has no card: a pod of speech's GPU image would stay Pending on nvidia.com/gpu, and the Kustomization
          # speech, which waits, would never turn Ready; the Deployment applies and runs no pod, so its image
          # stays off the node too.
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: speech}
            patch: |
              - op: add
                path: /spec/patches
                value:
                  - target: {group: apps, kind: Deployment, name: speech-gpu}
                    patch: |
                      - op: add
                        path: /spec/replicas
                        value: 0
YAML
fi
cat >> "$overlay/kustomization.yaml" <<'YAML'
          # The acestep-worker runs no pod in k3d, so its image stays off the node. The scoring-worker's, about 4 GB and
          # most of the pull time, stays off the Job too: the Job would pull it before songmaker's layer starts, and the
          # wait for every Kustomization would then run that pull and the layer's start one after the other. Its own pod
          # pulls it beside the rest of the layer's start, as without a pull layer; the Job mounts web and music-worker,
          # which pods of the layer run.
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: songmaker-pull}
            patch: |
              - op: add
                path: /spec/patches
                value:
                  - target: {group: batch, kind: Job, name: pull}
                    patch: |
                      apiVersion: batch/v1
                      kind: Job
                      metadata:
                        name: pull
                      spec:
                        template:
                          spec:
                            containers:
                              - name: pull
                                volumeMounts:
                                  - mountPath: /images/acestep-worker
                                    $patch: delete
                                  - mountPath: /images/scoring-worker
                                    $patch: delete
                            volumes:
                              - name: acestep-worker
                                $patch: delete
                              - name: scoring-worker
                                $patch: delete
          # The personas container takes no authority, and the public MCP URLs of hopin and skat live in personas.toml, a
          # ConfigMap, so its pod could not trust the tunnel stand-in's certificate and would never turn Ready; the
          # Deployment applies and runs no pod.
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: personas}
            patch: |
              - op: add
                path: /spec/patches
                value:
                  - target: {group: apps, kind: Deployment, name: personas}
                    patch: |
                      - op: replace
                        path: /spec/replicas
                        value: 0
          # k3d has no card: the device plugin's DaemonSet applies and schedules nowhere.
          - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: nvidia}
            patch: |
              - op: add
                path: /spec/patches
                value:
                  - target: {group: apps, kind: DaemonSet, name: nvidia-device-plugin-daemonset}
                    patch: |
                      - op: add
                        path: /spec/template/spec/nodeSelector
                        value: {nvidia.com/gpu.present: "true"}
YAML
# The other layers whose containers trust the authority; songmaker's entries went with its own above.
for layer in "${!trust_entries_of_layer[@]}"; do
  emit_layer_patches "$layer" "${trust_entries_of_layer[$layer]}" >> "$overlay/kustomization.yaml"
done
cat >> "$overlay/kustomization.yaml" <<'YAML'
      # The overlay's build drops the root, which a machine that applied the committed sync first already lists in its
      # inventory; the annotation keeps the pruning of that stale entry from deleting the root and, with it, every layer.
      - op: add
        path: /metadata/annotations
        value:
          kustomize.toolkit.fluxcd.io/prune: disabled
YAML
# The layers outside the part never exist, so nothing waits for them; a layer that depends on one of them is in the part's
# closure by construction.
deleted_layer_patch="$(cat <<'YAML'
      - op: add
        path: /spec/patches/-
        value:
          target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: @LAYER@}
          patch: |
            $patch: delete
            apiVersion: kustomize.toolkit.fluxcd.io/v1
            kind: Kustomization
            metadata: {name: @LAYER@, namespace: flux-system}
YAML
)"
if [ "${#layers_outside_the_part[@]}" -gt 0 ]; then
  {
    printf '%s\n' '  - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: flux-system}' '    patch: |'
    for layer in "${layers_outside_the_part[@]}"; do printf '%s\n' "${deleted_layer_patch//@LAYER@/${layer}}"; done
  } >> "$overlay/kustomization.yaml"
fi
# The source is the job's own repository, which holds the run's commit on one branch: Flux reads that commit and
# nothing a landing or a push moves. It stays so in the object applied here and in Flux's build.
candidate_ref="{branch: ${CANDIDATE_BRANCH}, commit: ${CANDIDATE_REVISION}}"
candidate_patches="$(cat <<'YAML'
  - target: {group: source.toolkit.fluxcd.io, kind: GitRepository, name: flux-system}
    patch: |
      - op: replace
        path: /spec/ref
        value: @CANDIDATE_REF@
      - op: replace
        path: /spec/url
        value: @CANDIDATE_URL@
  - target: {group: kustomize.toolkit.fluxcd.io, kind: Kustomization, name: flux-system}
    patch: |
      - op: add
        path: /spec/patches/-
        value:
          target: {group: source.toolkit.fluxcd.io, kind: GitRepository, name: flux-system}
          patch: |
            - op: replace
              path: /spec/ref
              value: @CANDIDATE_REF@
            - op: replace
              path: /spec/url
              value: @CANDIDATE_URL@
      # The PC's platform-secrets is a private repository read with its deploy key; the job reads the stand-in the
      # server serves beside the candidate, which needs no key, and k3d holds no Secret platform-secrets.
      - op: add
        path: /spec/patches/-
        value:
          target: {group: source.toolkit.fluxcd.io, kind: GitRepository, name: platform-secrets}
          patch: |
            - op: replace
              path: /spec/url
              value: @SECRETS_URL@
            - op: remove
              path: /spec/secretRef
YAML
)"
candidate_patches="${candidate_patches//@CANDIDATE_REF@/${candidate_ref}}"
candidate_patches="${candidate_patches//@SECRETS_URL@/${PLATFORM_SECRETS_SOURCE_URL}}"
printf '%s\n' "${candidate_patches//@CANDIDATE_URL@/${CANDIDATE_SOURCE_URL}}" >> "$overlay/kustomization.yaml"
# A second run, which moves the candidate to a child commit, takes spec.ref and spec.patches over from the field manager
# of Flux's own apply of the first run.
kubectl apply --server-side --force-conflicts -k "$overlay"
kubectl -n flux-system get kustomization flux-system -o yaml
