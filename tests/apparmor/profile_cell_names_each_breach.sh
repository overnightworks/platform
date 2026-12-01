#!/usr/bin/env bash
# profile_parses_and_its_notify_names_a_declared_service.sh passes on the repository and fails, naming the breach, for a
# profile that does not parse, a profile of another name, an entry that notifies an undeclared service or none, and a
# mise.toml with no entry for the copy.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
cell="$(dirname "${BASH_SOURCE[0]}")/profile_parses_and_its_notify_names_a_declared_service.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
source_file=host/apparmor/cri-containerd.apparmor.d
target=/etc/apparmor.d/cri-containerd.apparmor.d

"$cell" >/dev/null || fail "the cell refuses the repository's profile and mise.toml"
echo "the cell passes on the repository's profile and mise.toml"

# expect_breach <name> <text of the error>: the cell, run on the files the caller set in the environment, fails naming the text.
expect_breach() {
  local output
  if output="$("$cell" 2>&1)"; then fail "$1: the cell passed"; fi
  [[ $output == *"::error::"*"$2"* ]] || fail "$1: the cell printed '$output', which lacks '$2'"
  echo "$1: $2"
}

printf '%s\nsignal (send peer=unconfined,\n' "$(cat "$source_file")" >"$scratch/broken"
PROFILE_FILE="$scratch/broken" expect_breach "a profile that does not parse" "apparmor_parser refuses"

sed 's/^profile cri-containerd.apparmor.d /profile other.apparmor.d /' "$source_file" >"$scratch/renamed"
PROFILE_FILE="$scratch/renamed" expect_breach "a profile of another name" "holds no profile named cri-containerd.apparmor.d"

entry_range='/^\[bootstrap.files."\/etc\/apparmor.d\/cri-containerd.apparmor.d"\]/,/^$/'
sed "${entry_range}s/^notify = .*/notify = [\"apparmor-unknown\"]/" mise.toml >"$scratch/undeclared.toml"
cmp -s mise.toml "$scratch/undeclared.toml" && fail "the mutant mise.toml equals mise.toml"
MISE_FILE="$scratch/undeclared.toml" expect_breach "an entry that notifies an undeclared service" \
  "$target notifies apparmor-unknown, which [bootstrap.services] does not declare"

sed "${entry_range}{/^notify = /d}" mise.toml >"$scratch/silent.toml"
cmp -s mise.toml "$scratch/silent.toml" && fail "the mutant mise.toml equals mise.toml"
MISE_FILE="$scratch/silent.toml" expect_breach "an entry without notify" "the entry for $target notifies no service"

sed "${entry_range}s/^source = .*/source = \"host\/apparmor\/other\"/" mise.toml >"$scratch/unsourced.toml"
cmp -s mise.toml "$scratch/unsourced.toml" && fail "the mutant mise.toml equals mise.toml"
MISE_FILE="$scratch/unsourced.toml" expect_breach "a mise.toml with no entry for the copy" \
  "declares no file with the source $source_file"
