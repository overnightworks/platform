#!/usr/bin/env bash
# The one owner of what the cluster job derives from our public names, which are the hostnames of the tunnel's ingress
# lines (CLOUDFLARED_CONFIG, default infrastructure/cloudflared/config.yaml), run from the repository root:
#   --hostnames        one public name per line.
#   --service          the one URL every line forwards to; fails when the lines name more than one.
#   --stand-in         the cluster DNS name of the tunnel stand-in's Service, which tunnel_stand_in.yaml names.
#   --stand-in-deployment
#                      `<namespace> <name>` of the stand-in's Deployment, --stand-in-label its pod label as `key=value`,
#                      --stand-in-port the port it listens on and --stand-in-secret the Secret that holds its certificate,
#                      all of tunnel_stand_in.yaml.
#   --containers <part>
#                      the containers of the Deployments of the app layers (Kustomizations whose spec.path lies under
#                      ./apps/) in the part's closure that hold an env value which is a URL on a public name, one
#                      `<layer> <namespace> <Deployment> <container>` line each. An infrastructure layer is an origin
#                      behind the tunnel and never its client, so none is listed.
#   --serves <part>    `yes` when --containers lists something and the part's layers hold the Service the tunnel
#                      forwards to, else `no`: the cluster job's stand-in runs, and its trust patch applies, only then.
# The callers read stdout, so a refusal goes to stderr.
set -euo pipefail
fail() { echo "::error::$1" >&2; exit 1; }
here="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=render_layer.sh
source "$here/render_layer.sh"
config="${CLOUDFLARED_CONFIG:-infrastructure/cloudflared/config.yaml}"
layers_directory="${LAYERS_DIRECTORY:-clusters/pc}"

hostnames() { yq '.ingress[] | select(.hostname) | .hostname' "$config"; }

service() {
  local services
  services="$(yq '[.ingress[] | select(.hostname) | .service] | unique | .[]' "$config")"
  [ -n "$services" ] && [ "$(wc -l <<<"$services")" -eq 1 ] ||
    fail "the ingress lines of $config name '${services//$'\n'/ }', not exactly one service"
  echo "$services"
}

stand_in() {
  yq --no-doc 'select(.kind == "Service") | .metadata.name + "." + .metadata.namespace + ".svc.cluster.local"' "$here/tunnel_stand_in.yaml"
}

# stand_in_deployment <yq expression>: the expression on the stand-in's Deployment in tunnel_stand_in.yaml.
stand_in_deployment() {
  yq --no-doc "select(.kind == \"Deployment\") | $1" "$here/tunnel_stand_in.yaml"
}

# render_closure <part> <directory>: each layer of the part's closure that the job's own repository holds, rendered to
# <directory>/<layer>.yaml, with its spec.path in <directory>/<layer>.path. The layer platform-secrets reads another
# repository.
render_closure() {
  local layer path reason
  while read -r layer; do
    path="$(LAYER="$layer" yq --no-doc 'select(.kind == "Kustomization" and .metadata.name == strenv(LAYER) and .spec.sourceRef.name == "flux-system") | .spec.path' "$layers_directory"/*.yaml)"
    [ -n "$path" ] || continue
    reason="$(render_layer "$path" "$2/$layer.yaml")" || fail "the layer $layer does not render: $reason"
    echo "$path" >"$2/$layer.path"
  done < <("$here/part_closure.sh" "$1")
}

# containers_of <directory>: the lines of --containers for the layers render_closure rendered to the directory.
containers_of() {
  local pattern file layer
  # https://<host> followed by the end, a slash or a port.
  pattern="^https://($(hostnames | sed 's/[.]/\\./g' | paste -sd '|'))([/:]|\$)"
  for file in "$1"/*.yaml; do
    layer="$(basename "$file" .yaml)"
    [[ "$(cat "$1/$layer.path")" == ./apps/* ]] || continue
    PATTERN="$pattern" LAYER="$layer" yq --no-doc '
      select(.kind == "Deployment") | . as $workload | .spec.template.spec.containers[]
      | select([(.env // [])[] | (.value // "") | test(strenv(PATTERN))] | any)
      | strenv(LAYER) + " " + $workload.metadata.namespace + " " + $workload.metadata.name + " " + .name' "$file"
  done
}

containers() {
  local rendered
  rendered="$(mktemp --directory)"
  # shellcheck disable=SC2064
  trap "rm -rf '$rendered'" RETURN
  render_closure "$1" "$rendered"
  containers_of "$rendered"
}

serves() {
  local rendered url name namespace
  rendered="$(mktemp --directory)"
  # shellcheck disable=SC2064
  trap "rm -rf '$rendered'" RETURN
  render_closure "$1" "$rendered"
  [ -n "$(containers_of "$rendered")" ] || { echo no; return; }
  url="$(service)"
  name="${url#*://}"
  name="${name%%.*}"
  namespace="${url#*://*.}"
  namespace="${namespace%%.*}"
  if [ -n "$(NAME="$name" NAMESPACE="$namespace" yq --no-doc \
    'select(.kind == "Service" and .metadata.name == strenv(NAME) and .metadata.namespace == strenv(NAMESPACE)) | .metadata.name' \
    "$rendered"/*.yaml)" ]; then echo yes; else echo no; fi
}

case "${1:-}" in
  --hostnames) hostnames ;;
  --service) service ;;
  --stand-in) stand_in ;;
  --stand-in-deployment) stand_in_deployment '.metadata.namespace + " " + .metadata.name' ;;
  --stand-in-label) stand_in_deployment '.spec.selector.matchLabels | to_entries | .[0] | .key + "=" + .value' ;;
  --stand-in-port) stand_in_deployment '.spec.template.spec.containers[0].ports[0].containerPort' ;;
  --stand-in-secret) stand_in_deployment '.spec.template.spec.volumes[] | select(.secret) | .secret.secretName' ;;
  --containers) containers "${2:?the part}" ;;
  --serves) serves "${2:?the part}" ;;
  *) fail "usage: public_names.sh --hostnames | --service | --stand-in | --stand-in-deployment | --stand-in-label | --stand-in-port | --stand-in-secret | --containers <part> | --serves <part>" ;;
esac
