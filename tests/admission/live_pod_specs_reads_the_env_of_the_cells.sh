#!/usr/bin/env bash
# live_pod_specs.sh lists a host-qualified image reference in the env of a cell of the parts file, with the part, the
# cell's place and the variable as its location, so that the admission cells judge it like one of ci.yml's env values,
# and lists no value that is no reference.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export GITHUB_REPOSITORY_OWNER=owner
# shellcheck source=live_pod_specs.sh
source "$(dirname "${BASH_SOURCE[0]}")/live_pod_specs.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

image='ghcr.io/owner/app:v1@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
cat >"$scratch/parts.yaml" <<YAML
first:
  layers: [one]
second:
  cells:
    - run: cell.sh
    - run: cell.sh
      env: {PROBE_IMAGE: "$image", NAMESPACE: board, SENTENCE: "ghcr.io/owner/app with a space"}
YAML
CELL_PARTS_FILE="$scratch/parts.yaml"
CI_WORKFLOW="$scratch/ci.yml"
echo '{}' >"$CI_WORKFLOW"
references="$(env_references)"
expected="$CELL_PARTS_FILE second.cells[1].env.PROBE_IMAGE${FIELD_SEPARATOR}${image}"
[ "$references" = "$expected" ] || fail "the references of the cells' env were '$references', not '$expected'"
echo "the image of a cell's env is listed with its part, cell and variable, and no other value"
