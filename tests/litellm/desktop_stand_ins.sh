# shellcheck shell=bash
# Sourced by the cells that drive scripts/litellm_ui.sh: the stand-ins for the desktop programs it calls, which keep what
# they are given in files of the directory $STAND_INS names when the task runs.
# write_desktop_stand_ins <directory>: writes wl-copy and xdg-open into the directory, which the task finds first on PATH.
# wl-copy keeps its stdin as the file clipboard and empties it for --clear; after a copy it sends the signal
# STAND_IN_SIGNAL_AT_COPY names to its caller before it returns. xdg-open adds its address to the file address.
write_desktop_stand_ins() {
  printf '%s\n' '#!/usr/bin/env bash' \
    'if [ "${1-}" = --clear ]; then : >"$STAND_INS/clipboard"; exit 0; fi' \
    'cat >"$STAND_INS/clipboard"' \
    '[ -z "${STAND_IN_SIGNAL_AT_COPY-}" ] || kill "-$STAND_IN_SIGNAL_AT_COPY" "$PPID"' >"$1/wl-copy"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$1" >>"$STAND_INS/address"' >"$1/xdg-open"
  chmod +x "$1/wl-copy" "$1/xdg-open"
}
