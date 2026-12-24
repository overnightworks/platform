#!/usr/bin/env bash
# Proves on the proof layer that db:load-dump loads a synthetic dump and, over a newer schema, puts the database back to
# what the first load left, and leaves the layer suspended with its writers at 0 on a table of another owner that only the
# database holds and after an INT after its commit. It leaves the layer on the writers'
# path. Needs PROOF_LAYER, PROBE_IMAGE and RUNNER_TEMP.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=loader_proof_setup.sh
source "$(dirname "${BASH_SOURCE[0]}")/loader_proof_setup.sh"
# The loader and the interrupt test run as on the PC, against this cluster.
export KUBECONFIG="$HOME/.kube/config"
layer="$PROOF_LAYER"
# The sha256 of the whole database as pg_dump writes it; the fixed restrict key keeps two equal databases equal.
database_sum() {
  kubectl --namespace "$layer" exec postgres-0 --container postgres -- \
    sh -c 'set -o pipefail; pg_dump --restrict-key=fingerprint | sha256sum'
}

prepare_loader_proof
loaded --compare "$layer" "$dump" || fail "the fresh load exited non-zero"
writers_ran
grep -qxF "$key_table: 7 rows, 7 COPY lines in the dump, equal" "$output" &&
  grep -qxF 'public.spend_logs: 200000 rows loaded, 200000 in the dump, equal' "$output" ||
  fail "the fresh load did not verify $key_table and spend_logs equal"
loaded_sum="$(database_sum)"
# A newer version's migration: a table that references an old one, a key of one old table on another, a type, a sequence
# and a function.
sql "$layer" "CREATE TABLE newer_sessions (token text REFERENCES \"$key_table\");
  ALTER TABLE spend_logs ADD COLUMN token text REFERENCES \"$key_table\";
  CREATE TYPE newer_state AS ENUM ('on', 'off');
  CREATE SEQUENCE newer_numbers;
  CREATE FUNCTION newer_answer() RETURNS integer LANGUAGE sql RETURN 42" > /dev/null
[ "$(database_sum)" != "$loaded_sum" ] || fail "the newer schema did not change the sum of the database"
loaded --compare "$layer" "$dump" || fail "the load over a newer schema exited non-zero"
writers_ran
[ "$(database_sum)" = "$loaded_sum" ] ||
  fail "after the load over a newer schema the database differs from the one after the first load"
echo "a load and one over a newer schema left the same database, verified every table equal and printed no row"

# A table of another owner that only the database holds outlives the load: it must not resume.
superuser_sql "$layer" 'CREATE TABLE extra_empty (id integer); GRANT SELECT ON extra_empty TO PUBLIC' > /dev/null
if loaded --compare "$layer" "$dump"; then fail "a table only in the database did not stop the load"; fi
grep -qxF 'public.extra_empty: 0 rows loaded, 0 in the dump, DIFFERS' "$output" ||
  fail "the load did not name the table only the database holds"
held_back || fail "the Kustomization $layer resumed or its writer runs on data that differs from the dump"
superuser_sql "$layer" 'DROP TABLE extra_empty' > /dev/null
loaded --resume "$layer" || fail "--resume exited non-zero"
writers_ran
echo "a table only in the database left $layer suspended with its writers at 0 until --resume"

# An INT after the restore committed, before the loader saw kubectl's status. The wrapper lets the real
# kubectl run to its end and sends the INT only after the load's exec returned 0, which psql gives only after the COMMIT
# it was sent; the emptied key table differs from the dump's.
sql "$layer" "DELETE FROM \"$key_table\""
after_commit="$dump_dir/interrupt-after-commit"
mkdir "$after_commit"
cat > "$after_commit/kubectl" <<'WRAPPER'
#!/usr/bin/env bash
"$REAL_KUBECTL" "$@" || exit
case "$*" in *"DROP OWNED"*) kill -INT "$PPID"; exit 130 ;; esac
WRAPPER
chmod +x "$after_commit/kubectl"
real_kubectl="$(mise which kubectl)"
if REAL_KUBECTL="$real_kubectl" PATH="$after_commit:$PATH" MISE_DISABLE_TOOLS=kubectl \
  loaded "$layer" "$dump"; then
  fail "the load interrupted after its commit exited 0"
fi
[ "$(sql "$layer" "SELECT count(*) FROM \"$key_table\"")" = 7 ] ||
  fail "the restore had not committed when the INT came, so the cell missed the window after the commit"
grep -qF 'is unknown' "$output" && grep -qF -- "--resume $layer" "$output" &&
  ! grep -qF unchanged "$output" ||
  fail "the load interrupted after its commit did not report an unknown outcome naming --resume"
held_back || fail "the Kustomization $layer resumed or its writer runs after an INT after the commit"
loaded --resume "$layer" || fail "--resume exited non-zero"
writers_ran
echo "an INT after the commit left $layer suspended with its writers at 0, named --resume and claimed nothing"
