#!/usr/bin/env bash
# runner_steps_cite_the_specs_of_their_cells.sh passes on a workflow whose runner step of each phase cites each spec ID of
# the cells that phase lists once, in order, and names a step that lacks the line, one that cites an ID no cell cites, one
# that leaves out an ID a cell cites, and a phase no step runs.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=fixture_layers.sh
source "$(dirname "${BASH_SOURCE[0]}")/fixture_layers.sh"
check="$(dirname "${BASH_SOURCE[0]}")/runner_steps_cite_the_specs_of_their_cells.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# fresh <name>: a fixture whose part chain lists two cells that cite OPS-12 and OPS-2, and PD-1 and OPS-2, for the last
# phase, and one cell without a citation for the first, with a workflow whose three runner steps are right.
fresh() {
  make_fixture "$scratch/$1"
  printf '#!/usr/bin/env bash\n# Spec: OPS-12, OPS-2: a first cell.\n' >"$TREE_DIRECTORY/chain-cells/first.sh"
  printf '#!/usr/bin/env bash\n# Spec: PD-1, OPS-2.\n' >"$TREE_DIRECTORY/chain-cells/second.sh"
  printf '#!/usr/bin/env bash\necho none\n' >"$TREE_DIRECTORY/chain-cells/plain.sh"
  yq --inplace '.chain.cells = [{"run": "chain-cells/plain.sh", "after": "before-cluster"}, {"run": "chain-cells/first.sh"}, {"run": "chain-cells/second.sh"}]' "$PARTS_FILE"
  export WORKFLOW_FILE="$scratch/$1/ci.yml"
  cat >"$WORKFLOW_FILE" <<'YAML'
jobs:
  cluster:
    steps:
      - name: Before the cluster
        run: tests/flux/run_part_cells.sh before-cluster
      - name: Before the reconcile
        run: tests/flux/run_part_cells.sh before-reconcile
      - name: After the reconcile
        run: |
          # Spec: OPS-2, OPS-12, PD-1
          tests/flux/run_part_cells.sh after-reconcile
YAML
}

fresh whole
"$check" >/dev/null || fail "the check refuses a workflow whose runner steps cite the specs of their cells"
echo "the check passes on a workflow whose runner steps cite the specs of their cells"

fresh without_the_line
yq --inplace '(.jobs.cluster.steps[2].run) = "tests/flux/run_part_cells.sh after-reconcile"' "$WORKFLOW_FILE"
expect_breach "a runner step that cites nothing of its cells" \
  "after-reconcile cites [] and its cells cite [OPS-2, OPS-12, PD-1]" "$check"

fresh with_a_stale_id
yq --inplace '(.jobs.cluster.steps[0].run) = "# Spec: OPS-99\ntests/flux/run_part_cells.sh before-cluster"' "$WORKFLOW_FILE"
expect_breach "a runner step that cites an ID no cell of its phase cites" \
  "before-cluster cites [OPS-99] and its cells cite []" "$check"

fresh with_a_missing_id
yq --inplace '(.jobs.cluster.steps[2].run) = "# Spec: OPS-2, OPS-12\ntests/flux/run_part_cells.sh after-reconcile"' "$WORKFLOW_FILE"
expect_breach "a runner step that leaves out an ID a cell cites" \
  "after-reconcile cites [OPS-2, OPS-12] and its cells cite [OPS-2, OPS-12, PD-1]" "$check"

fresh without_the_step
yq --inplace 'del(.jobs.cluster.steps[1])' "$WORKFLOW_FILE"
expect_breach "a phase that no step runs" "no step of $WORKFLOW_FILE runs run_part_cells.sh before-reconcile" "$check"
