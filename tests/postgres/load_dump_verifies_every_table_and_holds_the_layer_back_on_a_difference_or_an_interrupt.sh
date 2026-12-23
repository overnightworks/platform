#!/usr/bin/env bash
# Proves on the proof layer that db:load-dump loads and repeats a synthetic dump, and leaves the layer suspended with its
# writers at 0 on a table only the database holds and after an INT after its commit. It leaves the layer on the writers'
# path. Needs PROOF_LAYER, PROBE_IMAGE and RUNNER_TEMP.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=loader_proof_setup.sh
source "$(dirname "${BASH_SOURCE[0]}")/loader_proof_setup.sh"
# The loader and the interrupt test run as on the PC, against this cluster.
export KUBECONFIG="$HOME/.kube/config"
layer="$PROOF_LAYER"

prepare_loader_proof
loaded --compare "$layer" "$dump" || fail "the fresh load exited non-zero"
writers_ran
grep -qxF "$key_table: 7 rows, 7 COPY lines in the dump, equal" "$output" &&
  grep -qxF 'public.spend_logs: 200000 rows loaded, 200000 in the dump, equal' "$output" ||
  fail "the fresh load did not verify $key_table and spend_logs equal"
loaded --compare "$layer" "$dump" || fail "the repeated load exited non-zero"
writers_ran
echo "a fresh and a repeated load verified every table equal, printed no row and restored the writers"

# A table the database holds and the dump does not survives pg_restore --clean: the load must not resume.
sql "$layer" 'CREATE TABLE extra_empty (id integer)'
if loaded --compare "$layer" "$dump"; then fail "a table only in the database did not stop the load"; fi
grep -qxF 'public.extra_empty: 0 rows loaded, 0 in the dump, DIFFERS' "$output" ||
  fail "the load did not name the table only the database holds"
held_back || fail "the Kustomization $layer resumed or its writer runs on data that differs from the dump"
sql "$layer" 'DROP TABLE extra_empty'
loaded --resume "$layer" || fail "--resume exited non-zero"
writers_ran
echo "a table only in the database left $layer suspended with its writers at 0 until --resume"

# An INT after the restore committed, before the loader saw kubectl's status. The wrapper lets the real
# kubectl run to its end and sends the INT only after the load's exec returned 0, which pg_restore
# --single-transaction gives only after its COMMIT; the emptied key table differs from the dump's.
sql "$layer" "DELETE FROM \"$key_table\""
after_commit="$dump_dir/interrupt-after-commit"
mkdir "$after_commit"
cat > "$after_commit/kubectl" <<'WRAPPER'
#!/usr/bin/env bash
"$REAL_KUBECTL" "$@" || exit
case "$*" in *"pg_restore --clean"*) kill -INT "$PPID"; exit 130 ;; esac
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
