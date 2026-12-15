#!/usr/bin/env bash
# run_part_cells.sh <phase>: runs the cells that the part CLUSTER_PART lists in PARTS_FILE for the phase, in the order of
# the list, each with its own `args` and with its own `env` on top of the caller's, so that no cell sees another's env.
# Prints one header line per cell, writes each cell's seconds and result to GITHUB_STEP_SUMMARY, and stops at the first
# cell that fails, with an error annotation titled by the cell. A cell's output is never piped, so a child it leaves in
# the background cannot hold the step. An unknown phase and a listed cell that the git repository does not track fail.
set -euo pipefail
# shellcheck source=cell_phases.sh
source "$(dirname "${BASH_SOURCE[0]}")/cell_phases.sh"
parts_file="${PARTS_FILE:-$(dirname "${BASH_SOURCE[0]}")/parts.yaml}"
part="${CLUSTER_PART:?the part whose cells run}"
phase="${1:?the phase: ${CELL_PHASES[*]}}"
summary="${GITHUB_STEP_SUMMARY:?the file of the step summary}"
case " ${CELL_PHASES[*]} " in
  *" $phase "*) ;;
  *) echo "::error::the phase $phase is none of ${CELL_PHASES[*]}"; exit 1 ;;
esac

# cell_field <index> <jq filter>: the filter's strings of the cell's entry, each ended by a NUL, which no value holds.
cell_field() {
  PART="$part" yq -o=json ".[strenv(PART)].cells[$1]" "$parts_file" | jq --raw-output0 "$2"
}

mapfile -t indexes < <(PART="$part" PHASE="$phase" DEFAULT="$DEFAULT_CELL_PHASE" yq \
  '.[strenv(PART)].cells // [] | to_entries | .[] | select((.value.after // strenv(DEFAULT)) == strenv(PHASE)) | .key' "$parts_file")
[ "${#indexes[@]}" -gt 0 ] || { echo "the part $part lists no cell for $phase"; exit 0; }

printf '### %s: %s\n\n| cell | seconds | result |\n| --- | --- | --- |\n' "$part" "$phase" >>"$summary"
for index in "${indexes[@]}"; do
  mapfile -d '' -t cell < <(cell_field "$index" '.run')
  mapfile -d '' -t arguments < <(cell_field "$index" '(.args // [])[] | tostring')
  mapfile -d '' -t variables < <(cell_field "$index" '(.env // {}) | to_entries[] | "\(.key)=\(.value)"')
  run="${cell[0]}"
  git ls-files --error-unmatch -- "$run" >/dev/null 2>&1 || {
    echo "::error title=$run::the part $part lists $run, which the repository does not track"
    exit 1
  }
  echo "$phase $part: $run ${arguments[*]}"
  SECONDS=0
  status=0
  env -- "${variables[@]}" "$run" "${arguments[@]}" || status=$?
  result=passed
  [ "$status" -eq 0 ] || result="failed with status $status"
  printf '| %s | %s | %s |\n' "$run" "$SECONDS" "$result" >>"$summary"
  [ "$status" -eq 0 ] || { echo "::error title=$run::$run $result"; exit "$status"; }
done
