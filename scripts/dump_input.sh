# shellcheck shell=bash
# Sourced where `kubectl exec --stdin` feeds a custom-format dump to a command in a Pod: db:load-dump and the cell that
# lists a dump.

# reading_whole_input: the words before such a command. `kubectl exec --stdin` does not return when a command ends with
# more input left than the buffers on the way hold, so what the command leaves is read too; its status stays the exec's.
reading_whole_input=(sh -c '"$@"; status=$?; cat >/dev/null; exit "$status"' sh)
