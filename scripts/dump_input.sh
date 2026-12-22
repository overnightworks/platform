# shellcheck shell=bash
# Sourced where `kubectl exec --stdin` feeds a custom-format dump to a command in a Pod: db:load-dump,
# keycloak:move-members and the cells that list a dump.

# reading_whole_input: the words before such a command. `kubectl exec --stdin` does not return when a command ends with
# more input left than the buffers on the way hold, so what the command leaves is read too; its status stays the exec's.
reading_whole_input=(sh -c '"$@"; status=$?; cat >/dev/null; exit "$status"' sh)

# list_dump <namespace>: pg_restore's list of the custom-format dump on stdin, run in the Postgres of the namespace, with
# pg_restore's status.
list_dump() {
  kubectl --namespace "$1" exec --stdin postgres-0 --container postgres -- \
    "${reading_whole_input[@]}" pg_restore --list >/dev/null
}
