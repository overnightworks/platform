# shellcheck shell=bash
# Sourced by the scripts that open an item on a repository's board once and never twice.

# board_item_state <repository> <title> <timeout seconds>: prints `open` when an open item of exactly that title is at
# the repository (owner/name), else `none`; fails with gh's exit status, its message on stderr, when the listing fails.
board_item_state() {
  local titles
  titles="$(timeout --foreground "$3" gh issue list --repo "$1" --state open --search "in:title \"$2\"" --json title)" || return $?
  if yq -p json -oy '.[].title' <<<"$titles" | grep -qxF -- "$2"; then echo open; else echo none; fi
}
