#!/usr/bin/env bash
# Proves that every [bootstrap.files] entry that holds a notify names at least one service and that [bootstrap.services]
# declares each name. MISE_FILE replaces the repository's mise.toml, which every_file_notify_names_each_breach.sh changes.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
mise_file="${MISE_FILE:-mise.toml}"
yq() { mise exec -- yq -p toml -oy "$@"; }

mapfile -t notifying < <(yq '.bootstrap.files | to_entries | .[] | select(.value | has("notify")) | .key' "$mise_file")
[ "${#notifying[@]}" -gt 0 ] || fail "$mise_file declares no file that notifies a service"
for target in "${notifying[@]}"; do
  mapfile -t notified < <(yq ".bootstrap.files[\"$target\"].notify[]" "$mise_file")
  [ "${#notified[@]}" -gt 0 ] || fail "the entry for $target notifies no service"
  for name in "${notified[@]}"; do
    [ "$(yq ".bootstrap.services | has(\"$name\")" "$mise_file")" = true ] ||
      fail "$target notifies $name, which [bootstrap.services] does not declare"
  done
done
echo "${#notifying[@]} files notify only declared services: ${notifying[*]}"
