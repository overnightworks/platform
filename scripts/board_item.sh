# shellcheck shell=bash
# Sourced by the scripts that open an item on a repository's board once and never twice.

# board_item_state <repository> <title> <timeout seconds>: prints `open` when an open item of exactly that title is at
# the repository (owner/name), else `none`; fails with gh's exit status, its message on stderr, when the listing fails,
# and with 1 when gh's answer is no JSON.
board_item_state() {
  local titles open_titles
  titles="$(timeout --foreground "$3" gh issue list --repo "$1" --state open --search "in:title \"$2\"" --json title)" || return $?
  open_titles="$(yq -p json -oy '.[].title' <<<"$titles")" || {
    echo "board_item_state: gh's listing of $1 is no JSON" >&2
    return 1
  }
  if grep -qxF -- "$2" <<<"$open_titles"; then echo open; else echo none; fi
}
