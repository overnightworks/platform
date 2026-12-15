#!/usr/bin/env bash
# Every cell or script that a step of the cluster job's legs runs for a part, by `matrix.part == 'name'` or by the test
# agents' list TEST_AGENTS_BY_PART, matches a glob of that part's `paths` in PARTS_FILE, so a changed cell selects the part
# that runs it, and no step runs a cell for a part that lists `cells` in PARTS_FILE, which run_part_cells.sh runs. Names
# each cell that no glob of its part claims and each cell a step runs for a part with `cells`, and fails after the last.
set -euo pipefail
export PARTS_FILE="${PARTS_FILE:-$(dirname "${BASH_SOURCE[0]}")/parts.yaml}"
workflow="${WORKFLOW_FILE:-.github/workflows/ci.yml}"
leg='.jobs.cluster'

breaches=0
checked=0
mapfile -t agent_parts < <(yq "$leg.env.TEST_AGENTS_BY_PART | fromjson | keys | .[]" "$workflow")
[ "${#agent_parts[@]}" -gt 0 ] || {
  echo "::error::$workflow names no part with test agents"
  exit 1
}

while IFS= read -r step; do
  condition="$(yq -p=json '.if' <<<"$step")"
  if [[ $condition == *TEST_AGENTS_BY_PART* ]]; then
    parts=("${agent_parts[@]}")
  else
    mapfile -t parts < <(grep -oE "matrix\.part == '[a-z0-9-]+'" <<<"$condition" | sed -E "s/.*'(.*)'/\1/")
  fi
  [ "${#parts[@]}" -gt 0 ] || continue
  mapfile -t cells < <(yq -p=json '.run' <<<"$step" | grep -oE '(tests|scripts)/[A-Za-z0-9_./-]+\.(sh|py)' | sort -u || true)
  for part in "${parts[@]}"; do
    if [ "$(PART="$part" yq '.[strenv(PART)].cells | length' "$PARTS_FILE")" -gt 0 ]; then
      echo "::error::the part $part lists its cells in $PARTS_FILE, and a step of $workflow runs ${cells[*]} for it"
      breaches=$((breaches + 1))
      continue
    fi
    mapfile -t globs < <(PART="$part" yq '.[strenv(PART)].paths[]' "$PARTS_FILE")
    for cell in "${cells[@]}"; do
      checked=$((checked + 1))
      claimed=0
      for glob in "${globs[@]}"; do
        if [[ $cell == $glob ]]; then claimed=1; break; fi
      done
      if [ "$claimed" -eq 0 ]; then
        echo "::error::the part $part runs $cell, which no glob of its paths in $PARTS_FILE claims"
        breaches=$((breaches + 1))
      fi
    done
  done
done < <(yq -o=json -I=0 "$leg.steps[] | select(.if != null and .run != null)" "$workflow")

[ "$breaches" -eq 0 ] || exit 1
echo "every one of $checked cells the parts run is claimed by the paths of its part"
