#!/usr/bin/env bash
# run_part_cells.sh runs the cells a part lists for a phase in their order, each with its own arguments and env (values
# with spaces and a multi-line value intact, none carried to the next cell), a cell without `after` in the default phase,
# stops at the first red cell with an error annotation that names it, writes the seconds and result of each cell to the
# step summary, and refuses an unknown phase and a cell the repository does not track.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=fixture_layers.sh
source "$(dirname "${BASH_SOURCE[0]}")/fixture_layers.sh"
runner="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/run_part_cells.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# fresh <name>: a fixture whose part chain lists cells that log what they receive to $CELL_LOG, which the case then changes.
fresh() {
  make_fixture "$scratch/$1"
  cd "$scratch/$1"
  cat >chain-cells/report.sh <<'SCRIPT'
#!/usr/bin/env bash
# Logs the cell's name, each argument and the values of the variables the cases set, one record per line.
printf '%s' "$(basename "$0")"
for argument in "$@"; do printf ' [%s]' "$argument"; done
printf ' SPACED=[%s] MULTILINE=[%s] LEAK=[%s]\n' "${SPACED-unset}" "${MULTILINE-unset}" "${LEAK-unset}"
SCRIPT
  cat >chain-cells/fail.sh <<'SCRIPT'
#!/usr/bin/env bash
echo "failing"
exit 7
SCRIPT
  chmod +x chain-cells/*.sh
  git add .
  export CLUSTER_PART=chain GITHUB_STEP_SUMMARY="$scratch/$1.summary"
  : >"$GITHUB_STEP_SUMMARY"
}
# run_phase <phase>: the runner's output with its status in $status.
run_phase() {
  status=0
  output="$("$runner" "$1" 2>&1)" || status=$?
}

fresh ordered
yq --inplace '.chain.cells = [
  {"run": "chain-cells/report.sh", "args": ["first one", "second"], "env": {"SPACED": "a value with spaces", "MULTILINE": "line one\nline two\n", "LEAK": "set"}},
  {"run": "chain-cells/report.sh", "after": "before-cluster"},
  {"run": "chain-cells/report.sh", "args": ["third"], "after": "after-reconcile"},
  {"run": "chain-cells/report.sh", "args": ["fourth"], "after": "before-reconcile"}]' "$PARTS_FILE"
git add .
run_phase after-reconcile
[ "$status" -eq 0 ] || fail "the runner failed on a green phase: $output"
first=$'report.sh [first one] [second] SPACED=[a value with spaces] MULTILINE=[line one\nline two\n] LEAK=[set]'
third='report.sh [third] SPACED=[unset] MULTILINE=[unset] LEAK=[unset]'
[[ $output == *"$first"*"$third"* ]] || fail "the cells of after-reconcile printed '$output', which lacks '$first' and then '$third'"
[[ $output != *"[fourth]"* ]] || fail "a cell of another phase ran in after-reconcile: $output"
echo "the cells of a phase run in their order, each with its own arguments and env and none carried over"
run_phase before-cluster
[ "$status" -eq 0 ] && [[ $output == *"report.sh SPACED=[unset]"* && $output != *"[third]"* ]] ||
  fail "before-cluster printed '$output', not its one cell"
echo "a cell runs only in the phase its after names"
grep -qF '| chain-cells/report.sh | ' "$GITHUB_STEP_SUMMARY" || fail "the step summary lacks a row of a cell: $(cat "$GITHUB_STEP_SUMMARY")"
[ "$(grep -c passed "$GITHUB_STEP_SUMMARY")" -eq 3 ] || fail "the step summary lacks a passed row per cell: $(cat "$GITHUB_STEP_SUMMARY")"
echo "the step summary holds a row per cell"

fresh red
yq --inplace '.chain.cells = [{"run": "chain-cells/fail.sh"}, {"run": "chain-cells/report.sh", "args": ["never"]}]' "$PARTS_FILE"
git add .
run_phase after-reconcile
[ "$status" -eq 7 ] || fail "the runner ended with $status, not the red cell's 7: $output"
[[ $output == *"::error title=chain-cells/fail.sh::"* ]] || fail "the runner printed no error annotation titled by the red cell: $output"
[[ $output != *"[never]"* ]] || fail "a cell ran after the red one: $output"
grep -qF 'failed with status 7' "$GITHUB_STEP_SUMMARY" || fail "the step summary lacks the red result: $(cat "$GITHUB_STEP_SUMMARY")"
echo "a red cell stops the phase, ends the runner with its status and is named by the annotation"

fresh unknown_phase
run_phase some-time-later
[ "$status" -ne 0 ] && [[ $output == *"::error::the phase some-time-later is none of "* ]] || fail "an unknown phase printed '$output' with status $status"
echo "an unknown phase fails"

fresh untracked
yq --inplace '.chain.cells = [{"run": "chain-cells/missing.sh"}]' "$PARTS_FILE"
git add .
run_phase after-reconcile
[ "$status" -ne 0 ] && [[ $output == *"::error title=chain-cells/missing.sh::"*"does not track"* ]] || fail "an untracked cell printed '$output' with status $status"
echo "a listed cell the repository does not track fails"
