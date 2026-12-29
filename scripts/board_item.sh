# shellcheck shell=bash
# Sourced by the scripts that open an item on a repository's board once and never twice.

# platform's own board, where its checks of itself open what they find.
platform_board_repository=overnightworks/platform

# board_item_state <repository> <title> <timeout seconds>: prints `open` when an open item of exactly that title is at
# the repository (owner/name), `none` when there is none, and `unreadable` when gh's answer is no JSON; fails with gh's
# exit status when the listing fails, the caller naming it.
board_item_state() {
  local titles open_titles
  titles="$(timeout --foreground "$3" gh issue list --repo "$1" --state open --search "in:title \"$2\"" --json title)" || return $?
  open_titles="$(yq -p json -oy '.[].title' <<<"$titles")" || {
    echo unreadable
    return 0
  }
  if grep -qxF -- "$2" <<<"$open_titles"; then echo open; else echo none; fi
}

# create_board_item <repository> <title> <timeout seconds>: opens the item with the body read from standard input and
# prints its URL; fails with gh's exit status.
create_board_item() {
  timeout --foreground "$3" gh issue create --repo "$1" --title "$2" --body-file -
}
