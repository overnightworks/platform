#!/usr/bin/env bash
# Proves that apparmor_parser accepts containerd's profile copy against the files of the host's apparmor package, that
# it names itself as the profile containerd looks for, and that its entry notifies only declared services. MISE_FILE
# and PROFILE_FILE replace the repository's mise.toml and the copy's content, which names_each_breach.sh changes.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
if ! command -v apparmor_parser >/dev/null; then
  apt-get install --yes --no-install-recommends apparmor >/dev/null
fi
source_file=host/apparmor/cri-containerd.apparmor.d
mise_file="${MISE_FILE:-mise.toml}"
profile_file="${PROFILE_FILE:-$source_file}"
yq() { mise exec -- yq -p toml -oy "$@"; }
target="$(yq ".bootstrap.files | to_entries | .[] | select(.value.source == \"$source_file\") | .key" "$mise_file")"
[ -n "$target" ] || fail "$mise_file declares no file with the source $source_file"

# --skip-kernel-load parses against /etc/apparmor.d's abi, tunables and abstractions and loads nothing.
parse_output="$(apparmor_parser --skip-kernel-load --skip-cache --skip-read-cache "$profile_file" 2>&1)" ||
  fail "apparmor_parser refuses $profile_file: $parse_output"

# containerd asks the kernel for a profile of this name and loads its own only when none is there.
profile_name="$(basename "$target")"
grep -qE "^profile $profile_name( |$)" "$profile_file" || fail "$profile_file holds no profile named $profile_name"

# Every name the file's notification holds is a service mise is told to manage.
mapfile -t notified < <(yq ".bootstrap.files[\"$target\"].notify[]" "$mise_file")
[ "${#notified[@]}" -gt 0 ] || fail "the entry for $target notifies no service"
for name in "${notified[@]}"; do
  [ "$(yq ".bootstrap.services | has(\"$name\")" "$mise_file")" = true ] ||
    fail "$target notifies $name, which [bootstrap.services] does not declare"
done
echo "apparmor_parser accepts $profile_file as the profile $profile_name, and $target notifies only declared services: ${notified[*]}"
