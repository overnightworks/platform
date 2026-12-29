#!/usr/bin/env bash
# Proves that apparmor_parser accepts containerd's profile copy against the files of the host's apparmor package and
# that it names itself as the profile containerd looks for. MISE_FILE and PROFILE_FILE replace the repository's
# mise.toml and the copy's content, which profile_cell_names_each_breach.sh changes.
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
target=/etc/apparmor.d/cri-containerd.apparmor.d
require_notifying_entry "$target" "$mise_file"

# --skip-kernel-load parses against /etc/apparmor.d's abi, tunables and abstractions and loads nothing.
parse_output="$(apparmor_parser --skip-kernel-load --skip-cache --skip-read-cache "$profile_file" 2>&1)" ||
  fail "apparmor_parser refuses $profile_file: $parse_output"

# containerd asks the kernel for a profile of this name and loads its own only when none is there.
profile_name="$(basename "$target")"
grep -qE "^profile $profile_name( |$)" "$profile_file" || fail "$profile_file holds no profile named $profile_name"

echo "apparmor_parser accepts $profile_file as the profile $profile_name"
