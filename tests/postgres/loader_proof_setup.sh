# shellcheck shell=bash
# Sourced by the scripts that prove the loader on the proof layer and by the cells that take its sql;
# defines functions only.
# prepare_loader_proof reads $layer (the proof layer), $PROBE_IMAGE, $RUNNER_TEMP and tests/postgres/writers from the
# working directory, and sets for its caller: layer_path, key_tables, key_table, dump, toc_dump, marker, output and
# keyless_dump (and dump_dir, sequence_start, job_uid, git_replicas, app_pods, which writers_ran and loaded use).
# Needs failure.sh sourced.
# postgres_psql <namespace> <psql option>...: psql in the namespace's Postgres container, which connects as the app's role
# unless an option names another.
postgres_psql() { local namespace="$1"; shift
  kubectl --namespace "$namespace" exec postgres-0 --container postgres -- psql --no-psqlrc --tuples-only --no-align \
    --set=ON_ERROR_STOP=1 "$@"; }
# sql <namespace> <sql>: the output of the SQL as the app's role, the owner of the database.
sql() { postgres_psql "$1" --command="$2"; }
# superuser_sql <namespace> <sql>: the same as the server's superuser postgres, which only the container's local trust reaches.
superuser_sql() { postgres_psql "$1" --username=postgres --command="$2"; }
# declared_reader_connections <namespace>: the connection limit the base declares for the role reader, read from the
# ConfigMap its Pod mounts as the volume roles.
declared_reader_connections() {
  local reader_configmap
  reader_configmap="$(kubectl --namespace "$1" get pod postgres-0 \
    -o jsonpath='{.spec.volumes[?(@.name=="roles")].configMap.name}')"
  kubectl --namespace "$1" get configmap "$reader_configmap" -o jsonpath='{.data.connections}'
}

# empty_database: the database as a fresh claim holds it, its public schema dropped with every table and view in it
# and re-created as PostgreSQL creates it; fails when a relation outside the system schemas remains.
empty_database() {
  sql "$layer" 'DROP SCHEMA public CASCADE; CREATE SCHEMA public AUTHORIZATION pg_database_owner;
    GRANT USAGE ON SCHEMA public TO PUBLIC' > /dev/null
  [ "$(sql "$layer" "SELECT count(*) FROM pg_class JOIN pg_namespace ON pg_namespace.oid = relnamespace
    WHERE nspname NOT IN ('pg_catalog', 'information_schema') AND nspname NOT LIKE 'pg_toast%'")" = 0 ] ||
    fail "the database of $layer still holds a relation after its public schema was re-created"
  echo "the database of $layer holds no relation, as on a fresh claim"
}

foreign_sessions() {
  superuser_sql "$layer" "SELECT count(*) FROM pg_stat_activity WHERE application_name = 'foreign_session'"
}

# hold_foreign_session [psql option]...: a psql of the superuser in the layer's Postgres that sleeps in a session of the
# layer's database, unless an option names another; returns once the session exists and sets foreign.
hold_foreign_session() {
  kubectl --namespace "$layer" exec postgres-0 --container postgres -- env PGAPPNAME=foreign_session \
    psql --no-psqlrc --username=postgres "$@" --command='SELECT pg_sleep(600)' > /dev/null 2>&1 &
  foreign=$!
  for _ in $(seq 30); do [ "$(foreign_sessions)" = 1 ] && break; sleep 1; done
  [ "$(foreign_sessions)" = 1 ] || fail "the foreign session did not start within 30 seconds"
}

# end_foreign_session: ends the held session, then fails when it had ended before this call.
end_foreign_session() {
  local held_through
  held_through="$(foreign_sessions)"
  superuser_sql "$layer" "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
    WHERE application_name = 'foreign_session'" > /dev/null
  wait "$foreign" || true
  [ "$held_through" = 1 ] || fail "the foreign session ended before the load did"
}

# held_back: the Kustomization $layer stays suspended and its Deployment writer at 0.
held_back() {
  [ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" = true ] &&
    [ "$(kubectl --namespace "$layer" get deployment writer -o jsonpath='{.spec.replicas}')" = 0 ]
}

# resumed_after <what>: fails when the Kustomization $layer stayed suspended after what is named.
resumed_after() {
  [ "$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.suspend}')" != true ] ||
    fail "the Kustomization $layer stayed suspended after $1"
}

prepare_loader_proof() {
# The writers: the Postgres base and a Deployment and a Job Flux applies from tests/postgres/writers, in place of
# the layer's own path and with the probe image, so the loader and the interrupts stop and restore real
# Flux-managed writers on a database no app writes. The root would revert the path, so it stays suspended until the
# proofs are done.
layer_path="$(kubectl --namespace flux-system get kustomization "$layer" -o jsonpath='{.spec.path}')"
mapfile -t app_pods < <(kubectl --namespace "$layer" get pods -o name | grep -vx 'pod/postgres-0' || true)
flux suspend kustomization flux-system
kubectl --namespace flux-system patch kustomization "$layer" --type merge --patch "$(
  NAME="${PROBE_IMAGE%%:*}" DIGEST="${PROBE_IMAGE#*@}" yq --null-input --output-format json '
    {"spec": {"path": "./tests/postgres/writers",
      "images": [{"name": "busybox", "newName": strenv(NAME), "digest": strenv(DIGEST)}]}}')"
flux reconcile kustomization "$layer" --timeout=5m
# Flux pruned the layer's apps; their pods' sessions end with them.
[ "${#app_pods[@]}" = 0 ] || kubectl --namespace "$layer" wait "${app_pods[@]}" --for=delete --timeout=3m
empty_database
# The check reads key-tables from the ConfigMap's volume, which the kubelet refreshes only after a while.
key_tables="$(kubectl --namespace "$layer" get configmap postgres -o jsonpath='{.data.key-tables}')"
mounted_key_tables() { kubectl --namespace "$layer" exec postgres-0 --container postgres -- \
  cat /etc/postgres-checks/key-tables; }
for _ in $(seq 120); do [ "$(mounted_key_tables)" = "$key_tables" ] && break; sleep 1; done
[ "$(mounted_key_tables)" = "$key_tables" ] || fail "Postgres in $layer does not see the writers' key-tables within 2 minutes"
job_uid=""
git_replicas="$(yq 'select(.kind == "Deployment") | .spec.replicas' tests/postgres/writers/writers.yaml)"
# writers_ran: the Deployment runs at its replicas from Git and the Job is a new one, Complete.
writers_ran() {
  kubectl --namespace "$layer" rollout status deployment/writer --timeout=5m
  [ "$(kubectl --namespace "$layer" get deployment writer -o jsonpath='{.spec.replicas}')" = "$git_replicas" ] ||
    fail "the Deployment writer does not run at the replicas of Git"
  kubectl --namespace "$layer" wait job/writer-job --for=condition=Complete --timeout=5m
  new_uid="$(kubectl --namespace "$layer" get job writer-job -o jsonpath='{.metadata.uid}')"
  [ "$new_uid" != "$job_uid" ] || fail "the Job writer-job is the one before the load, not a re-created one"
  job_uid="$new_uid"
}
writers_ran
echo "Flux applies the Deployment writer and the Job writer-job in $layer"

# The loader on a synthetic dump made here: a fresh and a repeated load, a truncated copy, a refusal on a
# suspension it did not make, and both interrupts. Its rows carry a marker no output may show.
dump_dir="$RUNNER_TEMP/dumps"
mkdir -m 0700 "$dump_dir"
dump="$dump_dir/synthetic.dump"
marker="synthetic-row-$(openssl rand -hex 4)"
key_table="${key_tables%% *}"
# The dumps' sequence starts at a value of this run's own, which the restore sets and no output may show.
sequence_start="$((1000000000 + RANDOM * 32768 + RANDOM))"
# The app's role may not create a database; it owns this one, as it owns its own.
superuser_sql "$layer" "CREATE DATABASE synthetic OWNER \"$layer\""
kubectl --namespace "$layer" exec --stdin postgres-0 --container postgres -- psql --no-psqlrc --quiet \
  --set=ON_ERROR_STOP=1 --set=key_table="$key_table" --set=marker="$marker" --set=sequence_start="$sequence_start" \
  --dbname=synthetic <<'SQL'
CREATE SEQUENCE synthetic_numbers START :sequence_start;
CREATE TABLE :"key_table" (token text PRIMARY KEY, spend numeric);
CREATE TABLE spend_logs (id integer, payload text);
INSERT INTO :"key_table" SELECT :'marker' || '-' || i, i / 3.0 FROM generate_series(1, 7) i;
INSERT INTO spend_logs SELECT i, :'marker' || '-' || md5(i::text) FROM generate_series(1, 200000) i;
SQL
kubectl --namespace "$layer" exec postgres-0 --container postgres -- pg_dump --format=custom --dbname=synthetic \
  > "$dump"
# The same dump without the layer's key table, as another app's would be.
keyless_dump="$dump_dir/keyless.dump"
kubectl --namespace "$layer" exec postgres-0 --container postgres -- \
  pg_dump --format=custom --dbname=synthetic --exclude-table="$key_table" > "$keyless_dump"
# A second dump of the same tables with almost no rows and many empty ones, so its table of contents fills most
# of the file and pg_restore is still reading it at half.
toc_dump="$dump_dir/toc-heavy.dump"
kubectl --namespace "$layer" exec --stdin postgres-0 --container postgres -- psql --no-psqlrc --quiet \
  --set=ON_ERROR_STOP=1 --dbname=synthetic <<'SQL'
DELETE FROM spend_logs;
DO $$
BEGIN
  FOR i IN 1..500 LOOP
    EXECUTE format('CREATE TABLE toc_%s (a integer, b text, c text, d text, e text, f text, g text, h numeric)', i);
  END LOOP;
END
$$;
SQL
kubectl --namespace "$layer" exec postgres-0 --container postgres -- pg_dump --format=custom --dbname=synthetic \
  > "$toc_dump"
sql "$layer" 'DROP DATABASE synthetic'
output="$dump_dir/output"
# A load that does not return fails its cell: the bound ends only the processes it started.
loaded() {
  local status=0
  timeout --kill-after=30s 3m mise run db:load-dump "$@" > "$output" 2>&1 || status=$?
  cat "$output"
  ! grep -q "$marker" "$output" || fail "db:load-dump $* printed a row"
  ! grep -q "$sequence_start" "$output" || fail "db:load-dump $* printed a sequence's value"
  [ "$status" != 124 ] && [ "$status" != 137 ] || fail "db:load-dump $* did not return within 3 minutes"
  return "$status"
}
}
