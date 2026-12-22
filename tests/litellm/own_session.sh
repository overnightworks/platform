# shellcheck shell=bash
# Sourced by the cells that signal a `mise run` process alone: the run gets a session of its own, so that a cell waits
# for every process of it and ends no other.

# in_own_session, before a command and its arguments: starts them in a new session, whose id is the started process's
# pid. Python restores INT's default first, since a background job of a script ignores INT.
in_own_session=(python3 -I -c '
import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.setsid()
os.execvp(sys.argv[1], sys.argv[1:])')

# wait_for_session <session id>: returns once no process of the session is left; after 60 seconds it kills what is left
# and returns 1.
wait_for_session() {
  timeout 60 bash -c 'while pgrep --session "$0" >/dev/null; do sleep 0.2; done' "$1" ||
    { pkill -KILL --session "$1"; return 1; }
}
