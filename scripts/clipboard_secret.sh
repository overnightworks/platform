# shellcheck shell=bash
# Sourced by the tasks that hand the operator a secret on the clipboard. The caller's clean-up clears the clipboard while
# clipboard_holds_secret is true.
clipboard_holds_secret=false
# copy_secret <variable name>: puts the variable's value on the clipboard through wl-copy's stdin, never as an argument;
# returns wl-copy's failure.
copy_secret() {
  # Set first: a signal during the copy leaves the value on the clipboard.
  clipboard_holds_secret=true
  printf '%s' "${!1}" | wl-copy
}
# clear_clipboard: empties the clipboard; returns the failure, also of a clear that does not end.
clear_clipboard() {
  timeout -k 5 20 wl-copy --clear
}
