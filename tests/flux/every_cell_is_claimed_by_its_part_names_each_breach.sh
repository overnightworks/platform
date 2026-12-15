#!/usr/bin/env bash
# every_cell_is_claimed_by_its_part.sh passes on a workflow whose every cell a part runs is claimed by a glob of that
# part's paths, and names a cell that a step runs for a part by `matrix.part ==` and one that a step runs for the test
# agents' parts, when no glob of the part claims it, and a step that runs a cell for a part that lists `cells`.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=fixture_layers.sh
source "$(dirname "${BASH_SOURCE[0]}")/fixture_layers.sh"
check="$(dirname "${BASH_SOURCE[0]}")/every_cell_is_claimed_by_its_part.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# fresh <name>: a new fixture whose parts chain and single claim the cells that the workflow runs for them, and a
# workflow that runs a cell of chain by its name and one cell for the test agents of both parts, which the case then changes.
fresh() {
  make_fixture "$scratch/$1"
  yq --inplace '.chain.paths = ["tests/chain-cells/*", "tests/shared-cells/*"] | .single.paths = ["tests/shared-cells/*"]' "$PARTS_FILE"
  export WORKFLOW_FILE="$scratch/$1/ci.yml"
  cat >"$WORKFLOW_FILE" <<'YAML'
jobs:
  cluster:
    env:
      TEST_AGENTS_BY_PART: '{"chain": "agent-one", "single": "agent-two"}'
    steps:
      - name: A cell of chain
        if: matrix.part == 'chain'
        run: tests/chain-cells/cell.sh
      - name: A cell of the test agents
        if: fromJSON(env.TEST_AGENTS_BY_PART)[matrix.part] != null
        run: tests/shared-cells/agents.sh
YAML
}

fresh whole
"$check" >/dev/null || fail "the check refuses a workflow whose every cell is claimed by the paths of its part"
echo "the check passes on a workflow whose every cell is claimed by the paths of its part"

fresh unclaimed_by_name
yq --inplace '.chain.paths = ["tests/shared-cells/*"]' "$PARTS_FILE"
expect_breach "a cell of a part named by matrix.part that no glob claims" \
  "the part chain runs tests/chain-cells/cell.sh, which no glob of its paths in $PARTS_FILE claims" "$check"

fresh unclaimed_by_agents
yq --inplace '.single.paths = ["tests/chain-cells/*"]' "$PARTS_FILE"
expect_breach "a cell of the test agents that no glob of their part claims" \
  "the part single runs tests/shared-cells/agents.sh, which no glob of its paths in $PARTS_FILE claims" "$check"

fresh moved_by_name
yq --inplace '.chain.cells = [{"run": "tests/chain-cells/cell.sh"}]' "$PARTS_FILE"
expect_breach "a step that runs a cell for a part named by matrix.part that lists cells" \
  "the part chain lists its cells in $PARTS_FILE, and a step of $WORKFLOW_FILE runs tests/chain-cells/cell.sh for it" "$check"

fresh moved_by_agents
yq --inplace '.single.cells = [{"run": "tests/shared-cells/agents.sh"}]' "$PARTS_FILE"
expect_breach "a step that runs the test agents' cell for a part that lists cells" \
  "the part single lists its cells in $PARTS_FILE, and a step of $WORKFLOW_FILE runs tests/shared-cells/agents.sh for it" "$check"
