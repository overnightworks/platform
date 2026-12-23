# shellcheck shell=bash
# Sourced by the cells that drive a task which reaches the desktop: stand-ins for wl-copy and xdg-open, which keep what
# they are given in files of the directory $STAND_INS names when the task runs.
# write_desktop_stand_ins <directory>: writes wl-copy and xdg-open into the directory, which the task finds first on PATH.
# wl-copy adds its arguments to the file wl-copy-arguments, keeps its stdin as the file clipboard, adding a line to the
# file copies, and empties it for --clear, which fails with STAND_IN_CLEAR_FAILS and ignores TERM and does not end with
# STAND_IN_CLEAR_HANGS; with STAND_IN_CLEAR_SLOW a clear says on stderr that it empties the clipboard and takes a second
# to. After a copy it sends the signal STAND_IN_SIGNAL_AT_COPY names to the task, its caller's caller, before it returns,
# with STAND_IN_STOP_AT_COPY it stops the task's whole process group, as a shell's job, and with STAND_IN_COPY_HANGS a copy
# ignores TERM and does not end. xdg-open adds its address to the file address.
write_desktop_stand_ins() {
  printf '%s\n' '#!/usr/bin/env bash' \
    'echo "$*" >>"$STAND_INS/wl-copy-arguments"' \
    'if [ "${1-}" = --clear ] && [ -n "${STAND_IN_CLEAR_HANGS-}" ]; then trap "" TERM; exec sleep 600; fi' \
    'if [ "${1-}" = --clear ] && [ -n "${STAND_IN_CLEAR_SLOW-}" ]; then echo "the stand-in empties the clipboard" >&2; sleep 1; fi' \
    'if [ "${1-}" = --clear ]; then [ -z "${STAND_IN_CLEAR_FAILS-}" ] || exit 1; : >"$STAND_INS/clipboard"; exit 0; fi' \
    'cat >"$STAND_INS/clipboard"' \
    'echo copied >>"$STAND_INS/copies"' \
    '[ -z "${STAND_IN_COPY_HANGS-}" ] || { trap "" TERM; exec sleep 600; }' \
    '[ -z "${STAND_IN_STOP_AT_COPY-}" ] || kill -STOP -- "-$(ps -o pgid= -p $(ps -o ppid= -p "$PPID") | tr -d " ")"' \
    '[ -z "${STAND_IN_SIGNAL_AT_COPY-}" ] || kill "-$STAND_IN_SIGNAL_AT_COPY" $(ps -o ppid= -p "$PPID")' >"$1/wl-copy"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$1" >>"$STAND_INS/address"' >"$1/xdg-open"
  chmod +x "$1/wl-copy" "$1/xdg-open"
}
