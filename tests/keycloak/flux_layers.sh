# shellcheck shell=bash
# Sourced by the scripts under tests/keycloak/ that judge the layers of apps/: the one owner of which Kustomizations of
# clusters/pc/*.yaml are those layers, whose source is flux-system and whose path lies under apps.

# flux_app_layers <repository root> <yq projection>: the projection of every such Kustomization, one document per layer.
# A failing yq fails the caller's assignment, so a missing cluster directory is no empty answer.
flux_app_layers() {
  yq --no-doc 'select(.kind == "Kustomization") | select(.spec.sourceRef.name == "flux-system")
    | select((.spec.path // "") | test("^([.]/)?apps(/|$)")) | '"$2" "$1"/clusters/pc/*.yaml
}
