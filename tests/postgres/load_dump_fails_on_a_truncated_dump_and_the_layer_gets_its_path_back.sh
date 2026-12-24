#!/usr/bin/env bash
# Proves on the proof layer that db:load-dump resumes on unchanged data after a HUP to every process, as a closed terminal
# sends it, and after a truncated dump whose output nobody reads. Proves too that it loads nothing beside a psql in the
# container, that it fails on a dump without the layer's key table and on a truncated dump with the data unchanged, a
# newer table included, and reports an unknown outcome beside a materialized view, then gives the layer its own path back on an
# emptied database. Needs PROOF_LAYER, PROBE_IMAGE and RUNNER_TEMP.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=loader_proof_setup.sh
source "$(dirname "${BASH_SOURCE[0]}")/loader_proof_setup.sh"
# The loader runs as on the PC, against this cluster.
export KUBECONFIG="$HOME/.kube/config"
layer="$PROOF_LAYER"

prepare_loader_proof
loaded "$layer" "$dump" || fail "the load of the dump exited non-zero"
writers_ran

tests/postgres/interrupt_load.sh "$layer" "$dump" HUP > "$output" 2>&1 ||
  { cat "$output"; fail "interrupt_load.sh HUP failed"; }
cat "$output"
! grep -q "$marker" "$output" || fail "interrupt_load.sh HUP printed a row"
writers_ran

(
# A restore's psql can still be on its way to the server, so a psql in the container holds the load back. This one is
# connected to another database, so no count of sessions sees it.
hold_foreign_session --dbname=postgres
if DB_LOAD_DUMP_ALONE_SECONDS=5 loaded "$layer" "$dump"; then fail "the load ran beside a psql in the container"; fi
end_foreign_session
grep -qF 'still holds another session' "$output" && ! grep -qF 'in one transaction' "$output" ||
  fail "a psql in the container did not stop the load before the restore"
[ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
  fail "the Kustomization $layer stayed suspended after a load that loaded nothing"
writers_ran
echo "a psql in the container, connected to another database, held the load back and the Kustomization $layer resumed"
) || true

# A dump without the layer's key table commits nothing, since the load would replace the data with another app's.
if loaded "$layer" "$keyless_dump"; then fail "the load of a dump without $key_table exited 0"; fi
grep -qF "the data is unchanged; resuming the Kustomization $layer" "$output" ||
  fail "the load of a dump without $key_table did not report the data unchanged"
[ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
  fail "the Kustomization $layer stayed suspended after the load of a dump without $key_table"
writers_ran
[ "$(sql "$layer" "SELECT count(*) FROM \"$key_table\"")" = 7 ] || fail "the failed load changed $key_table"
echo "a dump without $key_table failed to load, the data is unchanged and the Kustomization $layer resumed"

# A table of a newer schema, which the emptying drops and a load that fails has to keep.
sql "$layer" "CREATE TABLE newer_sessions (token text REFERENCES \"$key_table\");
  INSERT INTO newer_sessions SELECT token FROM \"$key_table\"" > /dev/null
truncated="$dump_dir/truncated.dump"
head -c "$(($(stat -c %s "$dump") / 2))" "$dump" > "$truncated"
if loaded --compare "$layer" "$truncated"; then fail "the truncated load exited 0"; fi
[ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
  fail "the Kustomization $layer stayed suspended after the failed load"
writers_ran
[ "$(sql "$layer" "SELECT count(*) FROM \"$key_table\"")" = 7 ] || fail "the failed load changed $key_table"
[ "$(sql "$layer" 'SELECT count(*) FROM newer_sessions')" = 7 ] || fail "the failed load changed the newer table"
[ "$(stat -c %a "$truncated.load.log")" = 600 ] || fail "$truncated.load.log is not at 0600"
echo "the truncated copy failed to load, the data is unchanged and the Kustomization $layer resumed"

# The reader ends at the last line before the restore, so nothing the task says after it can be printed. The load above
# left its log, which this run has to write anew.
rm -f "$truncated.load.log"
if timeout --kill-after=30s 3m mise run db:load-dump "$layer" "$truncated" 2>&1 |
  sed '/loading .* in one transaction/q' > "$output"; then
  fail "the truncated load into a pipe nobody reads exited 0"
fi
cat "$output"
grep -q 'loading .* in one transaction' "$output" || fail "the run never said that it loads, so its reader never left"
[ -s "$truncated.load.log" ] || fail "the restore did not run in the load into a pipe nobody reads"
[ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
  fail "the Kustomization $layer stayed suspended after the failed load into a pipe nobody reads"
writers_ran
[ "$(sql "$layer" "SELECT count(*) FROM \"$key_table\"")" = 7 ] || fail "the failed load changed $key_table"
echo "a failed load whose reader had left resumed the Kustomization $layer on unchanged data"

# A materialized view's rows are not in pg_dump's output, so the same failed load cannot prove them unchanged.
sql "$layer" 'CREATE MATERIALIZED VIEW stored_rows AS SELECT 1 AS one'
if loaded "$layer" "$truncated"; then fail "the truncated load exited 0 beside a materialized view"; fi
grep -qF 'is unknown' "$output" && ! grep -qF unchanged "$output" ||
  fail "a failed load beside a materialized view did not report an unknown outcome"
held_back || fail "the Kustomization $layer resumed beside a materialized view the fingerprint cannot cover"
sql "$layer" 'DROP MATERIALIZED VIEW stored_rows'
loaded --resume "$layer" || fail "--resume exited non-zero"
writers_ran
echo "a failed load beside a materialized view left $layer suspended with its writers at 0 until --resume"

# The layer's own path again, on an emptied database, so its apps start as on a fresh claim: the root, resumed, would
# revert the path, and Flux prunes the writers.
empty_database
kubectl --namespace flux-system patch kustomization "$layer" --type merge \
  --patch "{\"spec\": {\"path\": \"$layer_path\", \"images\": null}}"
flux resume kustomization flux-system --wait
flux reconcile kustomization "$layer" --timeout=5m
kubectl --namespace flux-system wait kustomization "$layer" --for=condition=Ready --timeout=5m
kubectl --namespace "$layer" wait deployment/writer job/writer-job --for=delete --timeout=2m
echo "the layer $layer is its own again and Ready on an emptied database, and Flux pruned the writers"
