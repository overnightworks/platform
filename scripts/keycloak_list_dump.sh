# shellcheck shell=bash
# Sourced by keycloak:move-members and the cell under tests/keycloak that lists a dump of keycloak.

# list_keycloak_dump <namespace>: pg_restore's list of the custom-format dump on stdin, run in the Postgres of the
# namespace, with pg_restore's status. pg_restore reads only the archive's table of contents, and `kubectl exec --stdin`
# does not return when a dump larger than the buffers on the way is left without a reader, so the rest is read too.
list_keycloak_dump() {
  kubectl --namespace "$1" exec --stdin postgres-0 --container postgres -- \
    sh -c 'pg_restore --list; status=$?; cat >/dev/null; exit "$status"' >/dev/null
}
