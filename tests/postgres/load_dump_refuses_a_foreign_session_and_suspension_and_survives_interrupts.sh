#!/usr/bin/env bash
# Proves, on the proof layer's Postgres loaded once from a synthetic dump, that db:load-dump waits for a foreign
# session once, names it once, loads nothing and resumes the layer; that it refuses a suspension it did not make and
# names --resume; that a load whose pg_restore fails early, with most of the dump unread, ends by itself with the data
# as before; and that pg_restore lists the toc-heavy dump and the loader recovers from an INT and a KILL at the restore
# of each dump. Needs PROOF_LAYER, PROBE_IMAGE and RUNNER_TEMP.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=loader_proof_setup.sh
source "$(dirname "${BASH_SOURCE[0]}")/loader_proof_setup.sh"
# shellcheck source=../../scripts/dump_input.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/dump_input.sh"
# The loader and the interrupt test run as on the PC, against this cluster.
export KUBECONFIG="$HOME/.kube/config"
layer="$PROOF_LAYER"
# list_dump: pg_restore's list of the custom-format dump on stdin, run in the layer's Postgres, with pg_restore's status.
list_dump() {
  kubectl --namespace "$layer" exec --stdin postgres-0 --container postgres -- \
    "${reading_whole_input[@]}" pg_restore --list >/dev/null
}

prepare_loader_proof
loaded "$layer" "$dump" || fail "the load of the dump exited non-zero"
writers_ran

# A foreign session held through the whole run: the load waits for it once, names it once and resumes. It runs as the
# superuser: the load counts sessions as the superuser, since the app's role sees no other role's session as a client
# backend.
foreign_sessions() {
  superuser_sql "$layer" "SELECT count(*) FROM pg_stat_activity WHERE application_name = 'foreign_session'"
}
kubectl --namespace "$layer" exec postgres-0 --container postgres -- env PGAPPNAME=foreign_session \
  psql --no-psqlrc --username=postgres --command='SELECT pg_sleep(600)' > /dev/null 2>&1 &
foreign=$!
for _ in $(seq 30); do [ "$(foreign_sessions)" = 1 ] && break; sleep 1; done
[ "$(foreign_sessions)" = 1 ] || fail "the foreign session did not start within 30 seconds"
if DB_LOAD_DUMP_ALONE_SECONDS=10 loaded "$layer" "$dump"; then fail "the load ran beside a foreign session"; fi
held_through="$(foreign_sessions)"
superuser_sql "$layer" "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
  WHERE application_name = 'foreign_session'" > /dev/null
wait "$foreign" || true
[ "$held_through" = 1 ] || fail "the foreign session ended before the load did"
[ "$(grep -c 'still holds another session' "$output")" = 1 ] && ! grep -qF 'in one transaction' "$output" ||
  fail "a foreign session did not cost exactly one wait and one line, or the load ran"
[ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
  fail "the Kustomization $layer stayed suspended after a load that loaded nothing"
writers_ran
echo "a foreign session cost one wait and one line, nothing loaded and the Kustomization $layer resumed"

flux suspend kustomization "$layer"
if loaded "$layer" "$dump"; then fail "the load ran on a Kustomization suspended by another"; fi
grep -qF -- "--resume $layer" "$output" || fail "the refusal does not name --resume"
flux resume kustomization "$layer" --wait
echo "the load refused a suspension it did not make and named --resume"

# A view outside the dump keeps pg_restore --clean from dropping the table it reads, so the restore fails at its first
# statements and reads almost none of a dump larger than the buffers on the way to it.
[ "$(stat -c %s "$dump")" -ge $((1024 * 1024)) ] || fail "the synthetic dump is smaller than 1 MiB"
sql "$layer" 'CREATE VIEW reads_spend_logs AS SELECT id FROM spend_logs'
# A subshell, so that a load that does not return still leaves the restore's own error in this cell's output.
(loaded "$layer" "$dump") && fail "the load ran through a DROP that a view forbids"
grep '^pg_restore: error' "$dump.load.log" | grep -F 'cannot drop table' || fail "pg_restore did not fail at the DROP"
grep -qF 'db:load-dump: pg_restore exited 1 with' "$output" &&
  grep -qF "the data is unchanged; resuming the Kustomization $layer" "$output" ||
  fail "a load whose pg_restore fails early did not end with its own message and the data unchanged"
[ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
  fail "the Kustomization $layer stayed suspended after the early failure"
writers_ran
[ "$(sql "$layer" 'SELECT count(*) FROM reads_spend_logs')" = 200000 ] &&
  [ "$(sql "$layer" "SELECT count(*) FROM \"$key_table\"")" = 7 ] || fail "the failed load changed the database"
sql "$layer" 'DROP VIEW reads_spend_logs'
echo "an early pg_restore failure ended the load by itself, the data unchanged and the Kustomization $layer resumed"

# pg_restore cannot list the first half of the toc-heavy dump, so its table of contents is the larger half.
list_dump 2> /dev/null < <(head -c "$(($(stat -c %s "$toc_dump") / 2))" "$toc_dump") &&
  fail "pg_restore listed the first half of the toc-heavy dump"
list_dump < "$toc_dump" || fail "pg_restore cannot list the toc-heavy dump"

for interrupted_dump in "$dump" "$toc_dump"; do
  for signal in INT KILL; do
    tests/postgres/interrupt_load.sh "$layer" "$interrupted_dump" "$signal" > "$output" 2>&1 ||
      { cat "$output"; fail "interrupt_load.sh $signal failed on ${interrupted_dump##*/}"; }
    cat "$output"
    ! grep -q "$marker" "$output" || fail "interrupt_load.sh $signal printed a row"
  done
done
