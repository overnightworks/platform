#!/usr/bin/env bash
# Every layer Kustomization of LAYERS_DIRECTORY is in the closure of a part other than core, so a scoped part applies it;
# every layer a part of PARTS_FILE names exists; core applies all layers; every glob of `paths` in PARTS_FILE matches a
# file the git repository at TREE_DIRECTORY tracks; and every cell of `cells` is such a file and runs in a phase of
# cell_phases.sh, with `args` a list and `env` a map. Names each breach and fails after the last.
set -euo pipefail
export PARTS_FILE="${PARTS_FILE:-$(dirname "${BASH_SOURCE[0]}")/parts.yaml}"
export LAYERS_DIRECTORY="${LAYERS_DIRECTORY:-clusters/pc}"
tree_directory="${TREE_DIRECTORY:-.}"
# shellcheck source=cell_phases.sh
source "$(dirname "${BASH_SOURCE[0]}")/cell_phases.sh"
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
mapfile -t tracked < <(git -C "$tree_directory" ls-files)

[ "$(yq '.core.layers' "$PARTS_FILE")" = all ] || breach "the part core of $PARTS_FILE does not apply all layers"

while read -r part glob; do
  matched=0
  for file in "${tracked[@]}"; do
    if [[ $file == $glob ]]; then matched=1; break; fi
  done
  [ "$matched" -eq 1 ] || breach "the glob $glob of the part $part in $PARTS_FILE matches no tracked file"
done < <(yq 'to_entries | .[] | .key as $part | (.value.paths // [])[] | $part + " " + .' "$PARTS_FILE")

while read -r part cell phase; do
  git -C "$tree_directory" ls-files --error-unmatch -- "$cell" >/dev/null 2>&1 ||
    breach "the cell $cell of the part $part in $PARTS_FILE is no tracked file"
  [[ " ${CELL_PHASES[*]} " == *" $phase "* ]] ||
    breach "the cell $cell of the part $part in $PARTS_FILE runs after $phase, which is none of ${CELL_PHASES[*]}"
done < <(DEFAULT="$DEFAULT_CELL_PHASE" yq 'to_entries | .[] | .key as $part | (.value.cells // [])[] | $part + " " + .run + " " + (.after // strenv(DEFAULT))' "$PARTS_FILE")

while read -r part cell; do
  breach "the cell $cell of the part $part in $PARTS_FILE has no list as args or no map as env"
done < <(yq 'explode(.) | to_entries | .[] | .key as $part | (.value.cells // [])[] | select(((.args // []) | tag) != "!!seq" or ((.env // {}) | tag) != "!!map") | $part + " " + .run' "$PARTS_FILE")

declare -A in_a_scoped_part=()
for part in "${parts[@]}"; do
  [ "$part" != core ] || continue
  stale=0
  while IFS= read -r layer; do
    if [ -z "${layer_exists[$layer]:-}" ]; then
      breach "the part $part of $PARTS_FILE names the layer $layer, which $LAYERS_DIRECTORY does not hold"
      stale=1
    fi
  done < <(PART="$part" yq '.[strenv(PART)].layers[]' "$PARTS_FILE")
  [ "$stale" -eq 0 ] || continue
  while IFS= read -r layer; do in_a_scoped_part["$layer"]=1; done < <("$part_closure" "$part")
done
for layer in "${layers[@]}"; do
  [ -n "${in_a_scoped_part[$layer]:-}" ] || breach "the layer $layer of $LAYERS_DIRECTORY is in the closure of no part but core"
done

[ "$breaches" -eq 0 ] || exit 1
echo "every one of ${#layers[@]} layers is in a part's closure, and every glob and cell of the ${#parts[@]} parts is a tracked file"
