#!/usr/bin/env bash
# every_file_notify_names_a_declared_service.sh passes on the repository's mise.toml and fails, naming the breach, for an
# entry that notifies an undeclared service or none, and for a mise.toml in which no entry notifies.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
cell="$(dirname "${BASH_SOURCE[0]}")/every_file_notify_names_a_declared_service.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

"$cell" >/dev/null || fail "the cell refuses the repository's mise.toml"
echo "the cell passes on the repository's mise.toml"

# mutant <name> <sed script>: a mise.toml changed by the script, which must differ from the repository's.
mutant() {
  sed "$2" mise.toml >"$scratch/$1.toml"
  cmp -s mise.toml "$scratch/$1.toml" && fail "the mutant mise.toml $1 equals mise.toml"
  return 0
}

# Only the last notifying entry, docker's, changes, so that the cell reds only by walking every entry.
mutant undeclared '/^\[bootstrap.files."\/etc\/docker\/daemon.json"\]/,/^$/s/^notify = .*/notify = ["service-unknown"]/'
MISE_FILE="$scratch/undeclared.toml" expect_breach "an entry that notifies an undeclared service" \
  "notifies service-unknown, which [bootstrap.services] does not declare" "$cell"

mutant silent 's/^notify = .*/notify = []/'
MISE_FILE="$scratch/silent.toml" expect_breach "an entry with an empty notify" "notifies no service" "$cell"

mutant unnotified '/^notify = /d'
MISE_FILE="$scratch/unnotified.toml" expect_breach "a mise.toml in which no entry notifies" \
  "declares no file that notifies a service" "$cell"
