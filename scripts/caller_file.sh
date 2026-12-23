# shellcheck shell=bash
# A dump's file as the caller names it, and a new dump's way to that name: it is written to <file>.partial and bears
# <file> only once it is whole, so no failure, interrupt or power loss leaves a part of a dump under that name. A task
# that makes one registers its clean-up with clean_up_at_end first.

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

is_there() { [ -e "$1" ] || [ -L "$1" ]; }

# make_partial_file: makes <file>.partial, new and empty, with the mode the task's umask gives, and sets partial_file to
# its path and partial_fd to a descriptor that writes to it. Returns 1, with the reason in file_refusal, when <file> or
# <file>.partial is there, which stays untouched, or the partial file cannot be made.
partial_file="" partial_fd=""
make_partial_file() {
  local taken
  # An empty name would make .partial in the caller's directory.
  if [ -n "$file" ]; then
    for taken in "$file" "$file.partial"; do
      ! is_there "$taken" || { file_refusal="$taken exists"; return 1; }
    done
    partial_file="$file.partial"
    # The command that makes the file also sets partial_fd, so no signal finds a made file that is not known as made.
    set -o noclobber
    { exec {partial_fd}>"$partial_file"; } 2>/dev/null
    set +o noclobber
  fi
  [ -n "$partial_fd" ] || { file_refusal="$file exists or cannot be created"; return 1; }
}

# name_partial_file: gives the partial file, which the task has checked, the name <file>, once its data is on the disk,
# as a power loss could else leave the name on a file that lacks them. It replaces no file. Returns 1, with the reason in
# file_refusal, when the flush or the rename fails.
name_partial_file() {
  sync -- "$partial_file" || { file_refusal="$partial_file cannot be flushed to the disk"; return 1; }
  # --no-clobber would end 0 when it kept an existing file.
  mv --update=none-fail --no-target-directory -- "$partial_file" "$file" || {
    file_refusal="$partial_file cannot be renamed to $file"
    ! is_there "$file" || file_refusal="$file appeared during the run and is not replaced"
    return 1
  }
}

# partial_file_named: whether the dump this run made bears <file> by now; asked before drop_partial_file. A partial file
# that something else removed leaves no <file>.
partial_file_named() { [ -n "$partial_fd" ] && [ ! -e "$partial_file" ] && [ -e "$file" ]; }

# drop_partial_file: deletes the partial file, if this run made one and it still has that name.
drop_partial_file() { [ -z "$partial_fd" ] || rm -f -- "$partial_file"; }
