# shellcheck shell=bash
# clean_up_at_end <function>: call it before the first thing is made. The function runs once in the main shell, with
# the exit status and, after a signal, the signal's name; a later call replaces it.
clean_up_at_end() {
  clean_up_function="$1"
  exec {clean_up_stderr_fd}>&2
  trap 'end_run "$?"' EXIT
  trap 'end_run 129 HUP' HUP
  trap 'end_run 130 INT' INT
  trap 'end_run 143 TERM' TERM
}
end_run() {
  # A second signal or a closed output must not cut the clean-up.
  trap "" HUP INT TERM PIPE
  trap - EXIT
  # A child forked a moment ago still carries the traps.
  [ "$BASHPID" = "$$" ] || exit "$1"
  set +e
  # A signal can come while a call's redirection holds stderr.
  exec 2>&"$clean_up_stderr_fd"
  "$clean_up_function" "$1" "${2-}"
  exit "$1"
}
