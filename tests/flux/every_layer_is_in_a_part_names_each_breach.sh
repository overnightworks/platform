#!/usr/bin/env bash
# every_layer_is_in_a_part.sh passes on a tree whose parts name only existing layers, and names a part that names a missing
# layer and a core that applies less than all layers.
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
"$check" >/dev/null || fail "the check refuses a tree whose parts name only existing layers"
echo "the check passes on a tree whose parts name only existing layers"

fresh stale
yq --inplace '.single.layers = ["alone", "retired"]' "$PARTS_FILE"
expect_breach "a stale name" "the part single of $PARTS_FILE names the layer retired" "$check"

fresh partial_core
yq --inplace '.core.layers = ["base"]' "$PARTS_FILE"
expect_breach "a core that applies less" "the part core of $PARTS_FILE does not apply all layers" "$check"
