#!/usr/bin/env bash
# every_layer_is_in_a_part.sh passes on a tree whose every layer is in a part and whose globs match tracked files, and names
# an orphan layer, a part that names a missing layer, a glob that matches no tracked file and a core that applies less
# than all layers, a cell that no file tracks, one that runs in an unknown phase, and one whose args are no list or whose
# env is no map.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=fixture_layers.sh
source "$(dirname "${BASH_SOURCE[0]}")/fixture_layers.sh"
check="$(dirname "${BASH_SOURCE[0]}")/every_layer_is_in_a_part.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# fresh <name>: a new fixture, which the case then changes.
fresh() { make_fixture "$scratch/$1"; }

fresh whole
yq --inplace '.chain.cells = [{"run": "chain-cells/cell.sh", "after": "before-cluster"}]' "$PARTS_FILE"
"$check" >/dev/null || fail "the check refuses a tree whose every layer is in a part"
echo "the check passes on a tree whose every layer is in a part"

fresh orphan
yq --inplace '.single.layers = []' "$PARTS_FILE"
expect_breach "an orphan layer" "the layer alone of $LAYERS_DIRECTORY is in the closure of no part but core" "$check"

fresh stale
yq --inplace '.single.layers = ["alone", "retired"]' "$PARTS_FILE"
expect_breach "a stale name" "the part single of $PARTS_FILE names the layer retired" "$check"

fresh dead_glob
yq --inplace '.chain.paths += ["moved-cells/*"]' "$PARTS_FILE"
expect_breach "a glob that matches nothing" \
  "the glob moved-cells/* of the part chain in $PARTS_FILE matches no tracked file" "$check"

fresh partial_core
yq --inplace '.core.layers = ["base"]' "$PARTS_FILE"
expect_breach "a core that applies less" "the part core of $PARTS_FILE does not apply all layers" "$check"

fresh missing_cell
yq --inplace '.chain.cells = [{"run": "chain-cells/gone.sh"}]' "$PARTS_FILE"
expect_breach "a cell that no file is" "the cell chain-cells/gone.sh of the part chain in $PARTS_FILE is no tracked file" "$check"

fresh unknown_phase
yq --inplace '.chain.cells = [{"run": "chain-cells/cell.sh", "after": "someday"}]' "$PARTS_FILE"
expect_breach "a cell of an unknown phase" \
  "the cell chain-cells/cell.sh of the part chain in $PARTS_FILE runs after someday, which is none of" "$check"

fresh args_no_list
yq --inplace '.chain.cells = [{"run": "chain-cells/cell.sh", "args": "foo"}]' "$PARTS_FILE"
expect_breach "args that are no list" \
  "the cell chain-cells/cell.sh of the part chain in $PARTS_FILE has no list as args or no map as env" "$check"

fresh env_no_map
yq --inplace '.chain.cells = [{"run": "chain-cells/cell.sh", "env": ["a"]}]' "$PARTS_FILE"
expect_breach "an env that is no map" \
  "the cell chain-cells/cell.sh of the part chain in $PARTS_FILE has no list as args or no map as env" "$check"
