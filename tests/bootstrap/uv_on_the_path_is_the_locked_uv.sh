#!/usr/bin/env bash
set -eo pipefail
export PATH="$HOME/.local/bin:$PATH"
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
locked="$(mise exec -- yq -p toml -oy '.tools["aqua:astral-sh/uv"][0].version' mise.lock)"
[[ $locked =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "mise.lock holds no version of uv: '$locked'"
other_home="$(mktemp -d)"
trap 'rm -rf "$other_home"' EXIT

# reports_the_locked_version <caller> <command>...: the command's --version names the program at the locked version.
reports_the_locked_version() {
  local caller="$1" reported
  shift
  reported="$("$@" --version 2>&1)" || fail "$caller: $program does not run: $reported"
  [[ "$reported " == "$program $locked "* ]] || fail "$caller: $program reports '$reported', mise.lock holds $locked"
  echo "$caller: $reported"
}

# A unit or another repository's lane reaches the programs by their path, with none of this shell's environment.
for program in uv uvx; do
  path="$HOME/.local/bin/$program"
  reports_the_locked_version "this environment" "$path"
  reports_the_locked_version "an empty environment" env -i "$path"
  reports_the_locked_version "another HOME" env -i "HOME=$other_home" "$path"
  ln -s "$path" "$other_home/$program"
  reports_the_locked_version "a link on a narrowed PATH" env -i "PATH=$other_home" "$other_home/$program"
done
