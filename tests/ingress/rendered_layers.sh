# shellcheck shell=bash
# Sourced by the checks that judge what every layer of clusters/pc renders about the Services Ingresses route to.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../flux/render_layer.sh
source "$(dirname "${BASH_SOURCE[0]}")/../flux/render_layer.sh"

# The jq definition routed_service_names: on the objects of one render as an array, {namespace, name} once for every
# Service an Ingress names.
routed_service_names='def routed_service_names: [.[] | select(.kind == "Ingress") | (.metadata.namespace // "") as $namespace
  | [.spec.rules[]?.http.paths[]?.backend.service.name, .spec.defaultBackend.service.name]
  | map(select(. != null)) | .[] | {namespace: $namespace, name: .}] | unique | .[];'

# walk_layers <repository root> <render file> <judgement>: renders every Kustomization of <root>/clusters/pc whose path
# is a directory into the render file, as Flux renders it, and runs <judgement> <layer> <render file> on each. A layer
# Flux would render differently prints a JSON problem string instead. The root's own layer holds the Secrets alone.
walk_layers() {
  local root="$1" rendered="$2" judgement="$3" layer path nested status
  while read -r layer path; do
    [ "$path" != ./ ] || continue
    status=0
    nested="$(render_layer "$root/${path#./}" "$rendered")" || status=$?
    case "$status" in
      0) ;;
      2)
        jq --null-input --compact-output --arg layer "$layer" --arg nested "$nested" '"problem: \($layer) has no kustomization, and Flux renders its subdirectory \($nested) as a resource of its own"'
        continue ;;
      *) fail "$layer ($path) does not render" >&2 ;;
    esac
    "$judgement" "$layer" "$rendered" || fail "$layer could not be judged" >&2
  done < <(yq --no-doc 'select(.kind == "Kustomization") | .metadata.name + " " + .spec.path' "$root"/clusters/pc/*.yaml)
}

# add_layer <repository root> <layer>: the Kustomization in <root>/clusters/pc that walk_layers reads for <root>/apps/<layer>.
add_layer() {
  cat >>"$1/clusters/pc/apps.yaml" <<YAML
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: $2
spec:
  path: ./apps/$2
YAML
}
