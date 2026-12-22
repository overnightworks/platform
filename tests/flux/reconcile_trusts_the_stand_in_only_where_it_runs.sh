#!/usr/bin/env bash
# The overlay of reconcile_the_candidate_tree.sh mounts the tunnel stand-in's authority into the containers of the apps in a
# part that serves the public names, and mounts none where the caller sets WITHOUT_TUNNEL_STAND_IN, since it runs no stand-in
# and the ConfigMap would never exist. The overlay is built by `kubectl kustomize`; the apply is a fake that prints it.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
here="$(realpath "$(dirname "${BASH_SOURCE[0]}")")"
real_kubectl="$(command -v kubectl)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin"
cat >"$scratch/bin/kubectl" <<FAKE
#!/usr/bin/env bash
case "\$1" in
  kustomize) exec "$real_kubectl" "\$@" ;;
  apply) exec "$real_kubectl" kustomize "\${@: -1}" ;;
  *) exit 0 ;;
esac
FAKE
chmod +x "$scratch/bin/kubectl"
# shellcheck source=stand_in.vars
source <(grep -v '^#' "$here/stand_in.vars" | grep '^TUNNEL_STAND_IN_')

# overlay_of <run directory> <env arguments>...: what the reconcile script applies for the part core.
overlay_of() {
  local run="$1"
  shift
  mkdir "$run"
  (cd "$here/../.." && env PATH="$scratch/bin:$PATH" KUBECONFIG=/nonexistent MISE_DISABLE_TOOLS=kubectl RUNNER_TEMP="$run" \
    CLUSTER_PART=core CANDIDATE_BRANCH=candidate CANDIDATE_REVISION=0000 CANDIDATE_SOURCE_URL=http://candidate \
    PLATFORM_SECRETS_SOURCE_URL=http://secrets TUNNEL_STAND_IN_AUTHORITY="$TUNNEL_STAND_IN_AUTHORITY" \
    TUNNEL_STAND_IN_TRUST_DIRECTORY="$TUNNEL_STAND_IN_TRUST_DIRECTORY" "$@" "$here/reconcile_the_candidate_tree.sh")
}

with="$(overlay_of "$scratch/with")"
grep -qF "$TUNNEL_STAND_IN_AUTHORITY" <<<"$with" || fail "the overlay of the part core mounts no authority although core serves"
echo "the overlay of the part core mounts $TUNNEL_STAND_IN_AUTHORITY"
without="$(overlay_of "$scratch/without" WITHOUT_TUNNEL_STAND_IN=1)"
if grep -qF "$TUNNEL_STAND_IN_AUTHORITY" <<<"$without"; then fail "the overlay mounts the authority although WITHOUT_TUNNEL_STAND_IN is set"; fi
echo "the overlay mounts no authority with WITHOUT_TUNNEL_STAND_IN"
# A second add of /spec/patches on one layer replaces the first, so each layer takes exactly one.
repeated_layers="$(yq '.patches[] | select(.target.name == "flux-system") | .patch | from_yaml | .[] | select(.path == "/spec/patches") | .value[] | select(.patch | test("path: /spec/patches\n")) | .target.name' "$scratch/with/candidate-root/kustomization.yaml" | sort | uniq -d)"
[ -z "$repeated_layers" ] || fail "the overlay adds /spec/patches more than once to: $repeated_layers"
echo "the overlay adds /spec/patches once per layer"
