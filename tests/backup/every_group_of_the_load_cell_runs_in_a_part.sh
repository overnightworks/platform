#!/usr/bin/env bash
# Every group of cases that tests/backup/load_restores_dump_claim_and_bucket_of_one_snapshot.sh --groups prints is the
# argument of a run of that cell in a part of parts.yaml, so no case falls between the parts that run the cell; the check
# names each group no part lists, and does so on a copy of the parts file that lacks one.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PARTS_FILE="${PARTS_FILE:-$(dirname "${BASH_SOURCE[0]}")/../flux/parts.yaml}"
export CELL=tests/backup/load_restores_dump_claim_and_bucket_of_one_snapshot.sh
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

listed="$("$CELL" --groups)"
mapfile -t groups <<<"$listed"
[ -n "$listed" ] || fail "$CELL --groups names no group"

# every_group_is_listed <parts file>: fails naming each group that no part runs the cell with.
every_group_is_listed() {
  local group run missing=()
  run="$(yq 'to_entries | .[] | (.value.cells // [])[] | select(.run == strenv(CELL)) | (.args // [])[]' "$1")"
  for group in "${groups[@]}"; do
    grep -qxF -- "$group" <<<"$run" || missing+=("$group")
  done
  [ "${#missing[@]}" -eq 0 ] || fail "no part of $1 runs $CELL with the groups: ${missing[*]}"
}

every_group_is_listed "$PARTS_FILE"
echo "the parts run every group of $CELL: ${groups[*]}"

for group in "${groups[@]}"; do
  GROUP="$group" yq 'del(.[].cells[] | select(.run == strenv(CELL) and (.args // [])[0] == strenv(GROUP)))' \
    "$PARTS_FILE" >"$scratch/parts.yaml"
  expect_breach "parts without the group $group" "with the groups: $group" every_group_is_listed "$scratch/parts.yaml"
done
