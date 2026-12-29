#!/usr/bin/env bash
# public_names.sh on a fixture tree: --containers lists only the containers of app layers (spec.path under ./apps/) whose
# env holds a URL on a public name, ending at the end, a slash or a port, and leaves an infrastructure layer alone;
# --public-https-namespaces lists the namespaces of the app layers that hold the NetworkPolicy public-https;
# --serves is yes only where the part holds the Service the tunnel forwards to; --service refuses lines that name two. A part whose layer
# does not render is refused and leaves no rendered directory behind.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
public_names="$(realpath "$(dirname "${BASH_SOURCE[0]}")/public_names.sh")"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
mkdir -p clusters apps/web apps/other infrastructure/idp infrastructure/proxy

layer() { # <name> <path> <dependsOn>
  printf 'apiVersion: kustomize.toolkit.fluxcd.io/v1\nkind: Kustomization\nmetadata: {name: %s, namespace: flux-system}\nspec: {path: %s, sourceRef: {kind: GitRepository, name: flux-system}, dependsOn: [%s]}\n---\n' "$1" "$2" "$3"
}
{ layer web ./apps/web ""; layer other ./apps/other ""; layer idp ./infrastructure/idp ""; layer proxy ./infrastructure/proxy ""; } >clusters/layers.yaml
cat >parts.yaml <<'YAML'
core: {layers: all}
apps: {layers: [web, other]}
idp: {layers: [idp]}
proxy-and-web: {layers: [proxy, web]}
YAML
cat >config.yaml <<'YAML'
ingress:
  - hostname: example.org
    service: http://proxy.edge.svc.cluster.local:80
  - hostname: auth.example.org
    service: http://proxy.edge.svc.cluster.local:80
  - service: http_status:404
YAML
# deployment <namespace> <name> <env value>
deployment() {
  printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata: {name: %s, namespace: %s}\nspec: {template: {spec: {containers: [{name: main, env: [{name: URL, value: "%s"}]}]}}}\n' "$2" "$1" "$3"
}
policy() { printf -- '---\napiVersion: networking.k8s.io/v1\nkind: NetworkPolicy\nmetadata: {name: public-https, namespace: %s}\n' "$1"; }
{ deployment web-ns web "https://auth.example.org:8443/realm"; policy web-ns; } >apps/web/web.yaml
deployment other-ns other "https://auth.example.org.evil.test/" >apps/other/other.yaml
{ deployment idp-ns idp "https://auth.example.org"; policy idp-ns; } >infrastructure/idp/idp.yaml
printf 'apiVersion: v1\nkind: Service\nmetadata: {name: proxy, namespace: edge}\n' >infrastructure/proxy/proxy.yaml

run() { env CLOUDFLARED_CONFIG=config.yaml LAYERS_DIRECTORY=clusters PARTS_FILE=parts.yaml "$public_names" "$@"; }
expect() { # <label> <expected> <command>...
  local label="$1" expected="$2" actual
  shift 2
  actual="$("$@")"
  [ "$actual" = "$expected" ] || fail "$label is '$actual', not '$expected'"
  echo "$label: ${actual:-nothing}"
}
expect "the containers of core" "web web-ns web main" run --containers core
expect "the namespaces of core's apps that take public-https" "web-ns" run --public-https-namespaces core
expect "the namespaces of the part whose app takes no public-https" "" run --public-https-namespaces idp
expect "the containers of the apps' part" "web web-ns web main" run --containers apps
expect "the containers of the part with the infrastructure layer alone" "" run --containers idp
expect "the part with the app and the Service serves" yes run --serves proxy-and-web
expect "the part with the app and no Service serves" no run --serves apps
expect "the part with no app container serves" no run --serves idp

mkdir temporary
printf 'resources: [absent.yaml]\n' >apps/web/kustomization.yaml
if output="$(TMPDIR="$scratch/temporary" run --containers apps 2>&1)"; then fail "--containers passed a layer that does not render: $output"; fi
[[ $output == *"the layer web does not render"* ]] || fail "--containers refused with '$output'"
[ -z "$(ls -A temporary)" ] || fail "a failed render left $(ls -A temporary) behind"
echo "a layer that does not render is refused and leaves nothing behind"
rm apps/web/kustomization.yaml

sed -i '0,/proxy.edge/s|proxy.edge|other.edge|' config.yaml
if output="$(run --service 2>&1)"; then fail "--service passed with two services: $output"; fi
[[ $output == *"not exactly one service"* ]] || fail "--service refused with '$output'"
echo "--service refuses two services: $output"
