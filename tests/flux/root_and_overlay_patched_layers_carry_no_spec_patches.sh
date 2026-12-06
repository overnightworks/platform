#!/usr/bin/env bash
set -euo pipefail
# The job root's overlay adds spec.patches to the root and to the layers it patches, which would replace committed ones
# without a word (RFC 6902 add), and a layer's postBuild would make its committed build differ from what the cluster
# applies, which the release checks compare. The layers are those the applied root patches, read after the reconcile in
# the part core, which applies every layer.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
root_file=clusters/pc/flux-system/gotk-sync.yaml
# The Kustomizations of the files named $2 onward, with their patches or their postBuild, as "<name> with <fields>" lines.
carried_fields() {
  yq 'select(.kind == "Kustomization") | .metadata.name + " with " + (.spec | pick(["patches", "postBuild"]) | keys | join(","))' "${@:2}" |
    sed 's/ with $//' | grep -x "$1\( with .*\)\?" || true
}
objects="$(carried_fields flux-system "$root_file")"
case "$objects" in
  flux-system) echo "the root Kustomization in $root_file carries no spec.patches and no postBuild" ;;
  "flux-system with "*) fail "the root Kustomization in $root_file carries ${objects#flux-system with }, which the job root's overlay would replace" ;;
  *) fail "$root_file holds not exactly one Kustomization" ;;
esac
layer_records="$("$(dirname "${BASH_SOURCE[0]}")/overlay_patched_layers.sh")"
[ -n "$layer_records" ] || fail "the applied root patches no layer"
layer_count=0
while read -r layer layer_file; do
  objects="$(carried_fields "$layer" "$layer_file")"
  case "$objects" in
    "$layer") echo "the Kustomization $layer in $layer_file carries no spec.patches and no postBuild" ;;
    "$layer with "*) fail "the Kustomization $layer in $layer_file carries ${objects#"$layer" with }, which the job root's patch would replace or the build would not show" ;;
    *) fail "$layer_file holds not exactly one Kustomization $layer" ;;
  esac
  layer_count=$((layer_count + 1))
done <<<"$layer_records"
echo "the applied root patches $layer_count layers: $(cut -d ' ' -f 1 <<<"$layer_records" | paste -sd ' ')"
