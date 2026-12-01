#!/usr/bin/env bash
# profile_parses_and_is_named_for_containerd.sh passes on the repository and fails, naming the breach, for a profile
# that does not parse, a profile of another name, a mise.toml with no entry for the copy and an entry for it that
# notifies no service.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
cell="$(dirname "${BASH_SOURCE[0]}")/profile_parses_and_is_named_for_containerd.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
source_file=host/apparmor/cri-containerd.apparmor.d

"$cell" >/dev/null || fail "the cell refuses the repository's profile and mise.toml"
echo "the cell passes on the repository's profile and mise.toml"

printf '%s\nsignal (send peer=unconfined,\n' "$(cat "$source_file")" >"$scratch/broken"
PROFILE_FILE="$scratch/broken" expect_breach "a profile that does not parse" "apparmor_parser refuses" "$cell"

sed 's/^profile cri-containerd.apparmor.d /profile other.apparmor.d /' "$source_file" >"$scratch/renamed"
PROFILE_FILE="$scratch/renamed" expect_breach "a profile of another name" \
  "holds no profile named cri-containerd.apparmor.d" "$cell"

sed "s#^source = \"$source_file\"#source = \"host/apparmor/other\"#" mise.toml >"$scratch/unsourced.toml"
cmp -s mise.toml "$scratch/unsourced.toml" && fail "the mutant mise.toml equals mise.toml"
MISE_FILE="$scratch/unsourced.toml" expect_breach "a mise.toml with no entry for the copy" \
  "declares no file with the source $source_file" "$cell"

sed "/^\[bootstrap.files.\"\/etc\/apparmor.d\/cri-containerd.apparmor.d\"\]/,/^$/{/^notify = /d}" mise.toml >"$scratch/unnotified.toml"
cmp -s mise.toml "$scratch/unnotified.toml" && fail "the mutant mise.toml equals mise.toml"
MISE_FILE="$scratch/unnotified.toml" expect_breach "an entry for the copy that notifies no service" \
  "/etc/apparmor.d/cri-containerd.apparmor.d notifies no service" "$cell"
