#!/usr/bin/env bash
# The step of WORKFLOW_FILE that runs run_part_cells.sh for a phase carries the `# Spec:` line of the cells that PARTS_FILE
# lists for that phase, which quality reads only from a workflow step: the spec IDs on each cell's first line after the
# shebang, each once, by prefix and number. Names each phase whose step lacks or differs from the line it owes, with the
# line to write, and fails after the last.
set -euo pipefail
export PARTS_FILE="${PARTS_FILE:-$(dirname "${BASH_SOURCE[0]}")/parts.yaml}"
workflow="${WORKFLOW_FILE:-.github/workflows/ci.yml}"
tree_directory="${TREE_DIRECTORY:-.}"
# shellcheck source=cell_phases.sh
source "$(dirname "${BASH_SOURCE[0]}")/cell_phases.sh"

# spec_ids: the spec IDs read on stdin, each once, by prefix and number.
spec_ids() {
  grep -oE '[A-Z]+-[0-9]+' | sort -t- -k1,1 -k2,2n -u || true
}

breaches=0
for phase in "${CELL_PHASES[@]}"; do
  expected=""
  while read -r cell; do
    expected+="$(awk 'NR == 1 && /^#!/ {next} {print; exit}' "$tree_directory/$cell" | grep -E '^# Spec:' | spec_ids || true)"$'\n'
  done < <(PHASE="$phase" DEFAULT="$DEFAULT_CELL_PHASE" yq 'to_entries | .[] | .value.cells // [] | .[] | select((.after // strenv(DEFAULT)) == strenv(PHASE)) | .run' "$PARTS_FILE")
  expected="$(spec_ids <<<"$expected" | paste -sd, - | sed 's/,/, /g')"
  step="$(PHASE="$phase" yq '.jobs.cluster.steps[] | select((.run // "") | contains("run_part_cells.sh " + strenv(PHASE))) | .run' "$workflow")"
  [ -n "$step" ] || { echo "::error::no step of $workflow runs run_part_cells.sh $phase"; breaches=$((breaches + 1)); continue; }
  cited="$(grep -E '^# Spec:' <<<"$step" | spec_ids | paste -sd, - | sed 's/,/, /g' || true)"
  if [ "$cited" != "$expected" ]; then
    echo "::error::the step of $workflow that runs run_part_cells.sh $phase cites [$cited] and its cells cite [$expected]; its first line after run: | is '# Spec: $expected' when the cells cite any"
    breaches=$((breaches + 1))
  fi
done
[ "$breaches" -eq 0 ] || exit 1
echo "each step that runs run_part_cells.sh cites the specs of the cells it starts"
