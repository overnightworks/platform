# shellcheck shell=bash
# Sourced by the tasks that take a dump's file: backup:fetch, db:load-dump and keycloak:move-members.

# resolve_caller_file <file>: sets file to its absolute path, a relative one in the caller's directory, which mise keeps
# in MISE_ORIGINAL_CWD while the task runs in the repository's root. Returns 1, with the reason in file_refusal, when the
# path cannot be resolved or lies inside this checkout: a dump holds a whole database, and the repository is public.
resolve_caller_file() {
  local resolved checkout
  resolved="$(cd "${MISE_ORIGINAL_CWD?}" && realpath -- "$1")" ||
    { file_refusal="<file> cannot be resolved"; return 1; }
  # realpath drops a trailing slash; kept, so that no task writes a file for a name that says directory.
  [[ $1 != */ ]] || resolved+=/
  checkout="$(realpath -- "$(dirname "${BASH_SOURCE[0]}")/..")"
  [[ $resolved != "$checkout"/* ]] || { file_refusal="$resolved lies inside the repository's checkout"; return 1; }
  file="$resolved"
}
