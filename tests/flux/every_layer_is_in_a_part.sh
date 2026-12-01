#!/usr/bin/env bash
# Every layer a part of PARTS_FILE names exists in LAYERS_DIRECTORY, and core applies all layers. Names each breach and
# fails after the last.
set -euo pipefail
export PARTS_FILE="${PARTS_FILE:-$(dirname "${BASH_SOURCE[0]}")/parts.yaml}"
export LAYERS_DIRECTORY="${LAYERS_DIRECTORY:-clusters/pc}"
part_closure="$(dirname "${BASH_SOURCE[0]}")/part_closure.sh"

breaches=0
breach() {
  echo "::error::$1"
  breaches=$((breaches + 1))
}

mapfile -t layers < <("$part_closure" --layers)
declare -A layer_exists=()
for layer in "${layers[@]}"; do layer_exists["$layer"]=1; done
mapfile -t parts < <(yq 'keys | .[]' "$PARTS_FILE")

[ "$(yq '.core.layers' "$PARTS_FILE")" = all ] || breach "the part core of $PARTS_FILE does not apply all layers"

for part in "${parts[@]}"; do
  [ "$part" != core ] || continue
  while IFS= read -r layer; do
    [ -n "${layer_exists[$layer]:-}" ] ||
      breach "the part $part of $PARTS_FILE names the layer $layer, which $LAYERS_DIRECTORY does not hold"
  done < <(PART="$part" yq '.[strenv(PART)].layers[]' "$PARTS_FILE")
done

[ "$breaches" -eq 0 ] || exit 1
echo "core applies all ${#layers[@]} layers, and every layer the ${#parts[@]} parts name exists"
