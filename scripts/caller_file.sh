# shellcheck shell=bash
# Sourced by the tasks that take a dump's file: backup:fetch, db:load-dump and keycloak:move-members.

# resolve_caller_file <file>: sets file to its absolute path, a relative one in the caller's directory, which mise keeps
# in MISE_ORIGINAL_CWD while the task runs in the repository's root. A path realpath cannot resolve names no file a task
# can read or create; it is only made absolute, `..` kept, so that the task's own check refuses it with its own message,
# and an empty one stays empty. Returns 1, with the reason in file_refusal, when the path lies or, for one that cannot be
# resolved, would lead inside this checkout: a dump holds a whole database, and the repository is public.
resolve_caller_file() {
  local resolved location checkout
  if resolved="$(cd "${MISE_ORIGINAL_CWD?}" && realpath -- "$1" 2>/dev/null)"; then
    # realpath drops a trailing slash; kept, so that no task writes a file for a name that says directory.
    [[ $1 != */ ]] || resolved+=/
    location="$resolved"
  else
    resolved="$1"
    [[ -z $1 || $1 == /* ]] || resolved="$MISE_ORIGINAL_CWD/$1"
    location="${resolved:+$(realpath --canonicalize-missing -- "$resolved" 2>/dev/null)}"
  fi
  checkout="$(realpath -- "$(dirname "${BASH_SOURCE[0]}")/..")"
  [[ $location != "$checkout"/* ]] || { file_refusal="$location lies inside the repository's checkout"; return 1; }
  file="$resolved"
}
