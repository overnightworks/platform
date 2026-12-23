# shellcheck shell=bash
# Sourced by the tasks that hand the operator a secret on the clipboard. The caller's clean-up calls release_clipboard,
# which clears the clipboard while clipboard_holds_secret is true.
clipboard_holds_secret=false
# copy_secret <variable name>: puts the variable's value on the clipboard through wl-copy's stdin, never as an argument;
# returns wl-copy's failure, also of a copy that does not end. --foreground keeps the copy in reach of a Ctrl-C; a signal
# to the task alone waits until this returns.
copy_secret() {
  # Set first: a signal during the copy leaves the value on the clipboard.
  clipboard_holds_secret=true
  printf '%s' "${!1}" | timeout --foreground -k 5 20 wl-copy
}
# clear_clipboard: empties the clipboard; returns the failure, also of a clear that does not end.
clear_clipboard() {
  timeout -k 5 20 wl-copy --clear
}
# release_clipboard <task> <what the clipboard holds>: for a clean-up; empties a clipboard that holds a secret, and says
# so when that fails.
release_clipboard() {
  [ "$clipboard_holds_secret" = true ] || return 0
  clear_clipboard || echo "$1: the clipboard may still hold $2; copy something else over it" >&2
}
