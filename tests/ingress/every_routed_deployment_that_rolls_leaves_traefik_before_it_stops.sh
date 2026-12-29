#!/usr/bin/env bash
# every_routed_deployment_that_rolls_leaves_traefik_before_it_stops.sh: holds docs/app.md's stop that Traefik sees
# first. In every layer of clusters/pc, every Deployment behind an Ingress that rolls has the container routed, a preStop
# pause on its first container and a grace period above that pause, and one that is Recreate has neither the container
# nor a pause, which would only lengthen its outage. The pause and the grace period are read, never restated. Exits 1 on
# a breach, naming layer and Deployment, which are public.
set -euo pipefail
# shellcheck source=rendered_layers.sh
source "$(dirname "${BASH_SOURCE[0]}")/rendered_layers.sh"

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# routed_deployments <layer> <rendered YAML file>: one JSON line per Deployment whose pods a Service that an Ingress of
# the render names selects, or a problem string for a Service that is missing or selects none.
routed_deployments() {
  yq --output-format json --indent 0 '.' "$2" |
    jq --slurp --compact-output --arg layer "$1" "$routed_service_names"'
      . as $objects
      | routed_service_names
      | . as $routed
      | "\($layer): an Ingress routes to the Service \($routed.namespace)/\($routed.name)" as $route
      | ([$objects[] | select(.kind == "Service" and (.metadata.namespace // "") == $routed.namespace and .metadata.name == $routed.name)] | first) as $service
      | [$objects[] | select(.kind == "Deployment" and (.metadata.namespace // "") == $routed.namespace
          and (.spec.template.metadata.labels as $labels | ($service.spec.selector // {}) as $selector
            | ($selector | length > 0) and all($selector | to_entries[]; $labels[.key] == .value)))]
      | if $service == null then "problem: \($route), which the layer does not hold"
        elif length == 0 then "problem: \($route), which selects no Deployment of the layer"
        else .[] | .spec.template.spec as $spec
          | {layer: $layer, deployment: "\($routed.namespace)/\(.metadata.name)",
             strategy: (.spec.strategy.type // "RollingUpdate"),
             routed: ([$spec.containers[] | select(.name == "routed")] | length > 0),
             pause: $spec.containers[0].lifecycle.preStop.sleep.seconds,
             # The API server fills 30 s into a pod that names no grace period.
             grace: ($spec.terminationGracePeriodSeconds // 30)}
        end'
}

# judge_rows: reads the lines of routed_deployments and prints the problem lines and a line counting what it judged.
judge_rows() {
  jq --slurp --raw-output '
    ([.[] | strings]) as $problems
    | ([.[] | objects] | unique) as $rows
    | $problems[],
      (if ($rows | length) == 0 and ($problems | length) == 0 then "problem: no Ingress routes to a Deployment" else empty end),
      ($rows[] | "problem: \(.layer): the Deployment \(.deployment) is \(.strategy) and " as $breach
        | if .strategy == "RollingUpdate" then
            (if .routed then empty else $breach + "lacks the container routed" end),
            (if .pause == null then $breach + "has no preStop pause on its first container"
             elif .grace <= .pause then $breach + "has a grace period of \(.grace) s, not above its pause of \(.pause) s"
             else empty end)
          else
            (if .routed then $breach + "has the container routed" else empty end),
            (if .pause == null then empty else $breach + "has a preStop pause" end)
          end),
      "\($rows | length) routed Deployments"'
}

# judge_layers <repository root>: the problem lines of every layer of <root>/clusters/pc, and a line counting what it judged.
judge_layers() {
  walk_layers "$1" "$work/layer.yaml" routed_deployments | judge_rows
}

problems="$(judge_layers "$repository_root")"
echo "$problems"
[ -z "$(grep '^problem: ' <<<"$problems" || true)" ] || fail "a routed Deployment breaks the stop rule of docs/app.md"

# A throwaway root with a layer that rolls as skat does and the same layer as a Recreate without its Component's parts.
throwaway="$work/root"
mkdir -p "$throwaway/clusters/pc" "$throwaway/apps/rolling" "$throwaway/apps/recreating"
for layer in rolling recreating; do
  cat >>"$throwaway/clusters/pc/apps.yaml" <<YAML
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: $layer
spec:
  path: ./apps/$layer
YAML
done
kubectl kustomize "$repository_root/apps/skat" >"$work/skat.yaml"
on_deployment='select(.kind == "Deployment")'
spec="$on_deployment | .spec.template.spec"
routed="$(yq --output-format json "$spec | .containers[] | select(.name == \"routed\")" "$work/skat.yaml")"
pause="$(yq "$spec | .containers[0].lifecycle.preStop.sleep.seconds" "$work/skat.yaml")"
recreate="($on_deployment | .spec.strategy) = {\"type\": \"Recreate\"} | del($spec | .containers[] | select(.name == \"routed\")) | del($spec | .containers[0].lifecycle)"

# mutant <layer> <expected text> <description> <yq expression>: both layers fresh, the one changed by the expression.
mutant() {
  cp "$work/skat.yaml" "$throwaway/apps/rolling/render.yaml"
  yq "$recreate" "$work/skat.yaml" >"$throwaway/apps/recreating/render.yaml"
  yq --inplace "$4" "$throwaway/apps/$1/render.yaml"
  expect_problem "$2" "$3" judge_layers "$throwaway"
}

cp "$work/skat.yaml" "$throwaway/apps/rolling/render.yaml"
yq "$recreate" "$work/skat.yaml" >"$throwaway/apps/recreating/render.yaml"
unchanged="$(judge_layers "$throwaway")"
[ -z "$(grep '^problem: ' <<<"$unchanged" || true)" ] || fail "the throwaway root that keeps the rule is red: $unchanged"

mutant rolling "rolling: the Deployment skat/skat is RollingUpdate and lacks the container routed" "a rolling Deployment without routed" \
  "del($spec | .containers[] | select(.name == \"routed\"))"
mutant rolling "rolling: the Deployment skat/skat is RollingUpdate and lacks the container routed" "a Deployment that names no strategy, which rolls, without routed" \
  "del($on_deployment | .spec.strategy) | del($spec | .containers[] | select(.name == \"routed\"))"
mutant rolling "is RollingUpdate and has no preStop pause on its first container" "a rolling Deployment without the pause" \
  "del($spec | .containers[0].lifecycle)"
mutant rolling "is RollingUpdate and has a grace period of $pause s, not above its pause of $pause s" "a grace period no longer than the pause" \
  "($spec | .terminationGracePeriodSeconds) = $pause"
mutant recreating "recreating: the Deployment skat/skat is Recreate and has the container routed" "a Recreate Deployment with routed" \
  "($spec | .containers) += [$routed]"
mutant recreating "is Recreate and has a preStop pause" "a Recreate Deployment with a pause" \
  "($spec | .containers[0].lifecycle.preStop.sleep.seconds) = $pause"
mutant rolling "rolling: an Ingress routes to the Service skat/skat, which selects no Deployment of the layer" "a Service that selects no Deployment" \
  "($on_deployment | .spec.template.metadata.labels) = {}"
mutant rolling "rolling: an Ingress routes to the Service skat/skat, which selects no Deployment of the layer" "a pod label that only contains the selector's value" \
  "($on_deployment | .spec.template.metadata.labels.\"app.kubernetes.io/name\") = \"skat-web\""
mutant rolling "rolling: an Ingress routes to the Service skat/skat, which the layer does not hold" "an Ingress without its Service" \
  'select(.kind != "Service" or .metadata.name != "skat")'
rm "$throwaway/apps/recreating/render.yaml"
yq 'select(.kind != "Ingress")' "$work/skat.yaml" >"$throwaway/apps/rolling/render.yaml"
expect_problem "no Ingress routes to a Deployment" "a root without a routed Deployment" judge_layers "$throwaway"
echo "every routed Deployment that rolls leaves Traefik before it stops, and every mutant is red"
