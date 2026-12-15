#!/usr/bin/env bash
# Every part that lists the Grafana cell, which queries a stream Loki holds, applies alloy, the only component that ships
# pod lines to Loki.
set -euo pipefail
here="$(dirname "${BASH_SOURCE[0]}")"
export PARTS_FILE="${PARTS_FILE:-$here/parts.yaml}"
reader=tests/grafana/grafana_answers_both_data_sources_without_state_and_only_gatus_reaches_it.sh
mapfile -t parts < <(READER="$reader" yq 'to_entries | .[] | select((.value.cells // []) | map(.run) | contains([strenv(READER)])) | .key' "$PARTS_FILE")
[ "${#parts[@]}" -gt 0 ] || {
  echo "::error::no part of $PARTS_FILE lists $reader"
  exit 1
}
for part in "${parts[@]}"; do
  closure="$("$here/part_closure.sh" "$part")"
  grep -qxF alloy <<<"$closure" || {
    echo "::error::the part $part runs $reader, which reads Loki, and its closure lacks alloy"
    exit 1
  }
  echo "the part $part, which reads Loki's lines, applies alloy"
done
