#!/usr/bin/env bash
# A change of LiteLLM's image to a newer release carries its database forward and back. On an internal Docker network
# without a way out, with synthetic keys and values: the release of the old layer directory, started as its Deployment
# starts it (command, environment, user, read-only root, litellm-config.yaml), gets a person budget, an agent budget, an
# app key, a person on each budget and one over the person budget, and mocked calls until their spend is written. Its
# database is dumped and restored into an empty Postgres of the layer's image, whose app role app_role.sh declares. The
# checkout's release starts on that restored copy: the key, budget, customer, spend log and daily tables hold the same
# rows in every column the old database had, a call without a key gets 401 and leaves no spend log row, judged once the
# row of a later answered call is there, both people are answered and add to the key's spend, and the spent one gets 422
# budget_exceeded. The old release then starts on the database the new one migrated, which is the way back: the same
# shape, as schema_shape.sql reads it, the same rows, the same answers. Last the new release starts once more and gives
# the same answers. It prints each start's seconds and the shape of the old release's database. Where both layers name
# one image there is nothing to prove, which it says, as it does where the checkout's release is older than the old
# layer's: that is the way back, which the bump that brought the newer release has proven. An image whose tag is no
# version vX.Y.Z fails.
# Usage: tests/litellm/a_bump_carries_the_database_forward_and_back.sh <old layer directory>
set -euo pipefail
shopt -s inherit_errexit

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=litellm_image.sh
source "$repository_root/tests/litellm/litellm_image.sh"
# shellcheck source=end_user_call.sh
source "$repository_root/tests/litellm/end_user_call.sh"

[ "$#" = 1 ] || fail "usage: $0 <old layer directory>"
old_layer="$(cd "$1" && pwd)"
new_layer="$repository_root/infrastructure/litellm"
old_image="$(litellm_image "$old_layer/litellm.yaml")"
new_image="$(litellm_image "$new_layer/litellm.yaml")"
[ -n "$old_image" ] && [ -n "$new_image" ] || fail "a litellm.yaml holds no LiteLLM image"
if [ "$old_image" = "$new_image" ]; then
  echo "both layers name $new_image: no change of LiteLLM's image to prove"
  exit 0
fi
old_release="${old_image#*:}" new_release="${new_image#*:}"
old_release="${old_release%%@*}" new_release="${new_release%%@*}"
for release in "$old_release" "$new_release"; do
  [[ $release =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the tag '$release' of LiteLLM's image is no version vX.Y.Z"
done
newest="$(printf '%s\n' "$old_release" "$new_release" | "$repository_root/scripts/release_bump_newest.sh")"
if [ "$newest" != "$new_release" ]; then
  echo "$new_release is older than $old_release: the bump that brought the newer release has proven this way back"
  exit 0
fi
postgres_image="$(yq 'select(.kind == "StatefulSet") | .spec.template.spec.containers[] | select(.name == "postgres") |
  .image' "$repository_root/infrastructure/postgres/postgres.yaml")"

network="litellm-bump-cell-$$"
database="$network-postgres" gateway="$network-litellm"
work_directory="$(mktemp -d)"
cleanup() {
  local cell_status=$?
  # Every value the gateway holds is synthetic, so its log may be shown.
  [ "$cell_status" = 0 ] || docker logs --tail 50 "$gateway" 2>&1 || true
  docker rm --force --volumes "$gateway" "$database" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  rm -rf "$work_directory"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

master_key="sk-$(openssl rand -hex 16)"
app_key="sk-$(openssl rand -hex 16)"
database_password="$(openssl rand -hex 16)"
# Postgres reads the password file as its own user.
mkdir "$work_directory/password"
printf '%s' "$database_password" >"$work_directory/password/password"
chmod 755 "$work_directory/password"
chmod 644 "$work_directory/password/password"
docker network create --internal "$network" >/dev/null

# query <SQL>: the rows of one statement on LiteLLM's database, unaligned, as the app's role.
query() {
  docker exec "$database" psql --username=litellm --dbname=litellm --no-psqlrc --tuples-only --no-align \
    --set=ON_ERROR_STOP=1 --command="$1"
}
# start_database: an empty Postgres of the layer's image under the name postgres, its app role the one app_role.sh keeps.
start_database() {
  docker run --detach --name "$database" --network "$network" --network-alias postgres \
    --env POSTGRES_USER=postgres --env POSTGRES_DB=litellm --env PGUSER=litellm --env PGDATABASE=litellm \
    --env POSTGRES_PASSWORD_FILE=/run/secrets/postgres/password \
    --volume "$work_directory/password:/run/secrets/postgres:ro" \
    --volume "$repository_root/infrastructure/postgres/scripts:/etc/postgres-roles:ro" "$postgres_image" >/dev/null
  # The image's first start serves its socket alone, so only the loopback answers once the server is the final one.
  until_true 120 "Postgres answers on its loopback" docker exec "$database" pg_isready --quiet --host=127.0.0.1
  docker exec "$database" sh /etc/postgres-roles/app_role.sh keep
  [ "$(query 'SELECT rolsuper FROM pg_roles WHERE rolname = current_user')" = f ] ||
    fail "app_role.sh declared no app role without superuser rights"
}

# request <path> <bearer key or empty> <JSON body or empty>: sets status and answer of one request, a POST where there is
# a body, sent from LiteLLM's own container, as an internal network publishes no port; status 000 where nothing answers.
request() {
  local reply
  reply="$(docker exec --interactive "$gateway" python - "$port" "$1" "$2" "$3" <<'PYTHON'
import sys, urllib.error, urllib.request

port, path, key, body = sys.argv[1:]
headers = {"Content-Type": "application/json"}
if key:
    headers["Authorization"] = "Bearer " + key
request = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=body.encode() or None, headers=headers)
try:
    with urllib.request.urlopen(request, timeout=60) as response:
        print(response.status, response.read().decode(), sep="\n")
except urllib.error.HTTPError as error:
    print(error.code, error.read().decode(), sep="\n")
except OSError:
    print("000")
PYTHON
)" || reply=000
  status="${reply%%$'\n'*}"
  answer="${reply#*$'\n'}"
}
# admin <path> <JSON body>: a request with the master key, which must be answered with 200.
admin() {
  request "$1" "$master_key" "$2"
  [ "$status" = 200 ] || fail "$1 with the master key got $status: $answer"
}
# call <person>: judges a mocked completion by the person with the app key.
call() {
  request /v1/chat/completions "$app_key" "$(mocked_completion "$1")"
  judge_call "$status" "$answer"
}

gateway_ready() {
  [ "$(docker inspect --format '{{.State.Running}}' "$gateway")" = true ] || fail "LiteLLM stopped before it was ready"
  request "$ready_path" "" ""
  [ "$status" = 200 ]
}
# start_gateway <layer directory> <what starts>: LiteLLM as the layer's Deployment starts it, on the cell's database,
# the values of its Secrets synthetic; returns once its readiness path answers and prints how long that took.
start_gateway() {
  local layer="$1" spec image user config_directory temporary_directory name value from_secret earlier started
  local -a command environment_arguments=()
  local -A environment=()
  image="$(litellm_image "$layer/litellm.yaml")"
  spec="$(yq 'select(.kind == "Deployment" and .metadata.name == "litellm") | .spec.template.spec' "$layer/litellm.yaml")"
  mapfile -d '' -t command < <(yq --nul-output '.containers[0].command[]' <<<"$spec")
  while IFS= read -r -d '' name && IFS= read -r -d '' value && IFS= read -r -d '' from_secret; do
    if [ "$from_secret" = true ]; then
      case "$name" in
        LITELLM_MASTER_KEY) value="$master_key" ;;
        DATABASE_PASSWORD) value="$database_password" ;;
        *) value=synthetic ;;
      esac
    fi
    # As the kubelet does, a value's $(NAME) takes an earlier variable's value.
    for earlier in "${!environment[@]}"; do value=${value//"\$($earlier)"/"${environment[$earlier]}"}; done
    environment["$name"]="$value"
    environment_arguments+=(--env "$name=$value")
  done < <(yq --nul-output '.containers[0].env[] | [.name, .value // "", has("valueFrom")] | .[]' <<<"$spec")
  user="$(yq '(.securityContext.runAsUser | tostring) + ":" + (.securityContext.runAsGroup | tostring)' <<<"$spec")"
  config_directory="$(yq '.containers[0].volumeMounts[] | select(.name == "config") | .mountPath' <<<"$spec")"
  temporary_directory="$(yq '.containers[0].volumeMounts[] | select(.name == "tmp") | .mountPath' <<<"$spec")"
  port="$(yq '.containers[0].ports[0].containerPort' <<<"$spec")"
  ready_path="$(yq '.containers[0].readinessProbe.httpGet.path' <<<"$spec")"

  # Docker mounts a tmpfs noexec unless asked, while the Pod's emptyDir runs what is written there.
  docker run --detach --name "$gateway" --network "$network" --user "$user" --read-only --cap-drop ALL \
    --security-opt no-new-privileges --tmpfs "$temporary_directory:exec,mode=1777" "${environment_arguments[@]}" \
    --volume "$layer/litellm-config.yaml:$config_directory/config.yaml:ro" \
    --entrypoint "${command[0]}" "$image" "${command[@]:1}" >/dev/null
  started=$SECONDS
  until_true 420 "$2 is ready" gateway_ready
  echo "$2 is ready after $((SECONDS - started)) s"
}
# stop_gateway: stops LiteLLM as a rollout does, with time to write what it holds, and removes its container.
stop_gateway() {
  docker stop -t 60 "$gateway" >/dev/null
  docker rm "$gateway" >/dev/null
}

key_spend() { query "SELECT spend FROM \"LiteLLM_VerificationToken\" WHERE key_alias = 'cell'"; }
spent_more_than() { [ "$(query "SELECT spend > $1 FROM \"LiteLLM_VerificationToken\" WHERE key_alias = 'cell'")" = t ]; }
# serves <what answers>: both people are answered and add to the key's spend, and the one past the person budget is
# refused by it.
serves() {
  local person before
  before="$(key_spend)"
  for person in person-on-person-budget person-on-agent-budget; do
    call "$person"
    [ "$call_http" = 200 ] || fail "$1 answered the call of $person with $call_http, not 200"
  done
  call person-over-budget
  [ "$call_http" = 422 ] && [ "$call_cause" = end-user-limit ] ||
    fail "$1 answered the person over budget with $call_http ($call_cause), not 422 budget_exceeded"
  until_true 180 "$1 adds the calls' spend to the key" spent_more_than "$before"
  echo "$1 answers both people, adds their spend to the key and refuses the person over budget"
}

# kept_rows: per table of the old database's keys, budgets, customers, spend logs and daily spend: its name, row count
# and a digest of its rows in the columns the old database had.
kept_rows() {
  local table_columns table columns rows
  for table_columns in "${kept_tables[@]}"; do
    table="${table_columns%%|*}" columns="${table_columns#*|}"
    rows="$(query "SELECT count(*), md5(coalesce(string_agg(kept::text, E'\n' ORDER BY kept::text), ''))
      FROM (SELECT $columns FROM \"$table\") AS kept")"
    echo "$table $rows"
  done
}
# expect_kept <kept_rows before> <what happened>
expect_kept() {
  local now
  now="$(kept_rows)"
  [ "$now" = "$1" ] || {
    diff <(echo "$1") <(echo "$now") || true
    fail "$2 changed rows of the tables above (table count|digest)"
  }
  echo "$2 keeps the rows of ${#kept_tables[@]} tables"
}
schema_shape() {
  docker exec --interactive "$database" psql --username=litellm --dbname=litellm --no-psqlrc --set=ON_ERROR_STOP=1 \
    <"$repository_root/tests/litellm/schema_shape.sql"
}
applied_migrations() { query 'SELECT count(*) FROM "_prisma_migrations" WHERE finished_at IS NOT NULL'; }

start_database
start_gateway "$old_layer" "the old release"
model="$(yq '.model_list[0].model_name' "$old_layer/litellm-config.yaml")"
person_budget="$(yq '.litellm_settings.max_end_user_budget_id' "$old_layer/litellm-config.yaml")"
admin /budget/new "$(ID="$person_budget" yq --null-input --output-format json --indent 0 \
  '{"budget_id": strenv(ID), "max_budget": 10, "budget_duration": "1mo"}')"
admin /budget/new '{"budget_id": "agent-cell", "max_budget": 30, "budget_duration": "1mo"}'
# The fields `mise run litellm:key` sends, and the permission for mocked answers.
admin /key/generate "$(KEY="$app_key" MODEL="$model" yq --null-input --output-format json --indent 0 '{"key": strenv(KEY),
  "key_alias": "cell", "max_budget": 100, "budget_duration": "1mo", "max_parallel_requests": 4,
  "models": [strenv(MODEL)], "allowed_routes": ["/v1/chat/completions"], "enable_prompt_caching": true,
  "metadata": {"allow_client_mock_response": true}}')"
admin /customer/new '{"user_id": "person-on-agent-budget", "budget_id": "agent-cell"}'
admin /customer/new '{"user_id": "person-over-budget", "spend": 11}'
serves "the old release"
people="'person-on-person-budget', 'person-on-agent-budget'"
spend_written() {
  [ "$(query "SELECT count(DISTINCT end_user) FROM \"LiteLLM_SpendLogs\" WHERE end_user IN ($people)")" = 2 ] &&
    [ "$(query "SELECT count(*) FROM \"LiteLLM_EndUserTable\" WHERE user_id IN ($people) AND spend > 0")" = 2 ] &&
    [ "$(query "SELECT count(DISTINCT end_user_id) FROM \"LiteLLM_DailyEndUserSpend\" WHERE end_user_id IN ($people)")" = 2 ]
}
until_true 180 "the old release has written both people's spend" spend_written
stop_gateway

mapfile -t kept_tables < <(query "SELECT table_name, string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position)
  FROM information_schema.columns WHERE table_schema = 'public' AND (table_name LIKE 'LiteLLM\_Daily%' OR table_name IN
  ('LiteLLM_VerificationToken', 'LiteLLM_BudgetTable', 'LiteLLM_EndUserTable', 'LiteLLM_SpendLogs'))
  GROUP BY table_name ORDER BY table_name")
[ "${#kept_tables[@]}" -ge 5 ] || fail "the old database holds ${#kept_tables[@]} of the tables to compare"
seeded="$(kept_rows)"
echo "the shape of the old release's database (tests/litellm/schema_shape.sql):"
schema_shape
old_migrations="$(applied_migrations)"
docker exec "$database" pg_dump --username=litellm --dbname=litellm --format=custom >"$work_directory/litellm.dump"
docker rm --force --volumes "$database" >/dev/null
start_database
docker exec --interactive "$database" pg_restore --username=litellm --dbname=litellm --exit-on-error \
  <"$work_directory/litellm.dump"
expect_kept "$seeded" "the restore into an empty database"

start_gateway "$new_layer" "the new release on the restored copy"
expect_kept "$seeded" "the start of the new release"
echo "the new release applied $(($(applied_migrations) - old_migrations)) migrations to the $old_migrations of the old one"
spend_log_rows() { query 'SELECT count(*) FROM "LiteLLM_SpendLogs"'; }
rows_before="$(spend_log_rows)"
request /v1/chat/completions "" "$(mocked_completion person-without-a-key)"
[ "$status" = 401 ] || fail "the new release answered a call without a key with $status, not 401"
# Rows are written in batches, so the absence is judged once the row of a call sent after it is there.
call person-after-the-call-without-a-key
[ "$call_http" = 200 ] || fail "the new release answered a new person's call with $call_http, not 200"
later_row_written() {
  [ "$(query "SELECT count(*) FROM \"LiteLLM_SpendLogs\" WHERE end_user = 'person-after-the-call-without-a-key'")" = 1 ]
}
until_true 180 "the new release has written the row of the later call" later_row_written
[ "$(spend_log_rows)" = $((rows_before + 1)) ] || fail "the call without a key left a spend log row in the new release"
echo "the call without a key got 401 and left no spend log row"
serves "the new release"
stop_gateway

migrated="$(kept_rows)"
migrated_shape="$(schema_shape)"
start_gateway "$old_layer" "the old release on the database the new one migrated"
expect_kept "$migrated" "the start of the old release again"
[ "$(schema_shape)" = "$migrated_shape" ] || fail "the start of the old release again changed the database's shape"
serves "the old release on the migrated database"
stop_gateway

start_gateway "$new_layer" "the new release once more"
serves "the new release once more"
echo "$new_image carries the database of $old_image forward, and $old_image takes it back"
