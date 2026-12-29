#!/usr/bin/env bash
# A change of Keycloak's image carries its database forward and back, with synthetic people, clients and secrets. The old
# tree's hold serves the release that tree names with its realm, where the cell makes a person with a password, a theme
# and a group and a confidential client, signs in and keeps the refresh token. The database is dumped, restored into an
# empty one of the same Postgres and dropped, so every later start runs on the restored copy: the checkout's release,
# then the old release on what the new one migrated, which is the way back and changes the image alone, then the new
# release once more. Each starts with the environment and arguments of the checkout's manifests, the values the hold
# sets for itself kept, and gets the checkout's config-cli run; then it takes the refresh token from before, signs the
# person in, holds the same key ids, person and groups and refuses a pushed authorization request. Where both trees name
# one image, or the checkout's version is the older one, there is nothing to prove, which it says.
# Usage: tests/keycloak/a_bump_carries_the_database_forward_and_back.sh <old tree>
set -euo pipefail
shopt -s inherit_errexit
umask 077

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=admin_requests.sh
source "$repository_root/tests/keycloak/admin_requests.sh"

[ "$#" = 1 ] || fail "usage: $0 <old tree>"
old_tree="$(cd "$1" && pwd)"

# keycloak_value <tree> <yq expression on Keycloak's container>
keycloak_value() {
  yq "select(.kind == \"Deployment\") | .spec.template.spec.containers[] | select(.name == \"keycloak\") | $2" \
    "$1/infrastructure/keycloak/keycloak.yaml"
}
# version_of <image>: its tag.
version_of() {
  local reference="${1%@*}"
  echo "${reference##*:}"
}
old_image="$(keycloak_value "$old_tree" .image)"
new_image="$(keycloak_value "$repository_root" .image)"
[ -n "$old_image" ] && [ -n "$new_image" ] || fail "a keycloak.yaml holds no Keycloak image"
if [ "$old_image" = "$new_image" ]; then
  echo "both trees name $new_image: no change of Keycloak's image to prove"
  exit 0
fi
old_version="$(version_of "$old_image")" new_version="$(version_of "$new_image")"
if [ "$new_version" != "$old_version" ] &&
  [ "$(printf '%s\n' "$old_version" "$new_version" | "$repository_root/scripts/release_bump_newest.sh")" != "$new_version" ]; then
  echo "$new_image is older than the old tree's $old_image: the bump that brought the newer one has proven this way"
  exit 0
fi

work="$(mktemp -d)"
scratch="$work/scratch"
mkdir "$scratch"
RUNNER_TEMP="$scratch"
own_keycloak="keycloak-bump-cell-$$-keycloak" own_config_cli="keycloak-bump-cell-$$-config-cli"
hold_pid=""
cleanup() {
  local cell_status=$?
  # Every value the cell and the hold use is synthetic, so their logs may be shown.
  [ "$cell_status" = 0 ] || docker logs --tail 50 "$own_keycloak" 2>&1 || true
  # The hold cannot remove its network while a container of the cell is on it.
  docker rm --force "$own_keycloak" "$own_config_cli" >/dev/null 2>&1 || true
  if [ -n "$hold_pid" ]; then
    kill -TERM "$hold_pid" 2>/dev/null || true
    wait "$hold_pid" || true
    cat "$work/hold.out"
    [ "$cell_status" = 0 ] || tail -n 40 "$work/hold/hold.log" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkfifo "$work/stdin"
exec 3<>"$work/stdin"
"$old_tree/scripts/keycloak_hold.sh" --scratch "$work/hold" <"$work/stdin" >"$work/hold.out" 2>&1 3>&- &
hold_pid=$!
hold_ready() {
  kill -0 "$hold_pid" 2>/dev/null || fail "the old tree's hold ended before it was ready"
  grep -q '^READY ' "$work/hold.out"
}
until_true 900 "the old tree's hold is ready" hold_ready
ready="$(sed -n 's/^READY //p' "$work/hold.out")"
field() { jq --exit-status --raw-output ".$1" <<<"$ready"; }
local_url="$(field admin_url)"
realm="$(field realm)"
network="$(field keycloak_network)"
project="$(field project)"
admin_client="$(field admin_client_id)"
admin_secret_file="$(field admin_client_secret_file)"
hold_container() {
  docker ps --all --quiet --filter "label=com.docker.compose.project=$project" \
    --filter "label=com.docker.compose.service=$1"
}
hold_keycloak="$(hold_container keycloak)"
postgres="$(hold_container postgres)"
[ -n "$hold_keycloak" ] && [ -n "$postgres" ] || fail "the old tree's hold has no container of Keycloak or Postgres"

person=carried-person group=carried-group
password_file="$scratch/password"
# shellcheck source=sign_in.sh
source "$repository_root/tests/keycloak/sign_in.sh"
client=carried-app
redirect_uri=http://127.0.0.1/carried

openssl rand -hex 24 | tr -d '\n' >"$password_file"
create_person "$person" '{"theme": ["dark"]}'
person_uuid="$(person_id "$person")"
admin POST "$realm/groups" "{\"name\": \"$group\"}" >/dev/null
admin PUT "$realm/users/$person_uuid/groups/$(group_id_of "/$group")" >/dev/null
create_password_client "$client" \
  "{\"publicClient\": false, \"standardFlowEnabled\": true, \"redirectUris\": [\"$redirect_uri\"]}"
use_client_secret

sign_in_with_password() {
  request_token --data grant_type=password --data scope=openid --data-urlencode "username=$person" \
    --data-urlencode "password@$password_file"
}
# carried_state: the realm's key ids, the person and the person's groups, a line each.
carried_state() {
  admin GET "$realm/keys" | jq --compact-output '[.keys[].kid] | sort'
  admin GET "$realm/users/$person_uuid" |
    jq --compact-output '{username, enabled, email, firstName, lastName, attributes}'
  admin GET "$realm/users/$person_uuid/groups" | jq --compact-output '[.[].path] | sort'
}
# push_authorization: sets par_status to the status of the client's pushed authorization request.
push_authorization() {
  par_status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
    --data-urlencode "client_id=$client" "${client_auth[@]}" --data response_type=code --data scope=openid \
    --data-urlencode "redirect_uri=$redirect_uri" "$base_url/ext/par/request")"
}

sign_in_with_password
cp "$response_file" "$scratch/tokens-before"
state_before="$(carried_state)"
[[ $state_before != '[]'* && $state_before == *'"theme":["dark"]'* && $state_before == *"\"/$group\""* ]] ||
  fail "the old release holds no key, theme or group to carry: $state_before"
push_authorization
echo "the old tree's release answers the pushed authorization request with $par_status"
# A refusal proves something only of a request that the release takes with the feature on.
switched_off="$(keycloak_value "$old_tree" '.env[] | select(.name == "KC_FEATURES_DISABLED") | .value')"
[[ ",$switched_off," == *,par,* ]] || [ "$par_status" = 201 ] ||
  fail "the old release, its pushed authorization requests on, answered one with $par_status, not 201"

# environment_of <kind> <container> <manifest's file name> <hold's env file>: the env file of the container in the
# checkout's manifest: each literal as it stands, but for a name the hold set to another value than the old tree states,
# and each name without a literal as the hold set it.
environment_of() {
  local line name value literal entries manifest="infrastructure/keycloak/$3"
  local -A held=() old_literals=()
  entries="select(.kind == \"$1\") | .spec.template.spec.containers[] | select(.name == \"$2\") | .env[]"
  while IFS= read -r line; do held["${line%%=*}"]="${line#*=}"; done <"$4"
  while IFS= read -r -d '' name && IFS= read -r -d '' value; do
    old_literals["$name"]="$value"
  done < <(yq --nul-output "$entries | select(has(\"value\")) | [.name, .value] | .[]" "$old_tree/$manifest")
  while IFS= read -r -d '' name && IFS= read -r -d '' literal && IFS= read -r -d '' value; do
    if [ "$literal" = true ] && ! [[ -v "old_literals[$name]" && ${held[$name]} != "${old_literals[$name]}" ]]; then
      printf '%s=%s\n' "$name" "$value"
    elif [[ -v "held[$name]" ]]; then
      printf '%s=%s\n' "$name" "${held[$name]}"
    else
      fail "$manifest gives $name no literal value and the old tree's hold set none" >&2
    fi
  done < <(yq --nul-output "$entries | [.name, has(\"value\"), .value // \"\"] | .[]" "$repository_root/$manifest")
}
environment_of Deployment keycloak keycloak.yaml "$work/hold/keycloak.env" >"$work/keycloak.env"
environment_of Job config-cli config-cli.yaml "$work/hold/config-cli.env" >"$work/config-cli.env"

keycloak_port="$(keycloak_value "$repository_root" '.ports[] | select(.name == "http") | .containerPort')"
mapfile -t keycloak_arguments < <(keycloak_value "$repository_root" '.args[]')
# mount_path <name of a volume>: where the checkout's Keycloak mounts it.
mount_path() { keycloak_value "$repository_root" ".volumeMounts[] | select(.name == \"$1\") | .mountPath"; }
theme_directory="$(mount_path theme)"
temporary_directory="$(mount_path tmp)"
config_cli_value() {
  yq "select(.kind == \"Job\") | .spec.template.spec.containers[] | select(.name == \"config-cli\") | $1" \
    "$repository_root/infrastructure/keycloak/config-cli.yaml"
}
config_cli_image="$(config_cli_value .image)"
mapfile -t config_cli_command < <(config_cli_value '.command[]')
realms_directory="$(config_cli_value '.volumeMounts[] | select(.name == "realms") | .mountPath')"

docker stop -t 60 "$hold_keycloak" >/dev/null
# The app's role dumps and restores, so it owns the copy as it owns the original.
docker exec "$postgres" sh -euc 'createdb --username=postgres --owner="$PGUSER" carried
  pg_dump --username="$PGUSER" --format=custom --file=/tmp/carried.dump "$PGDATABASE"
  pg_restore --username="$PGUSER" --dbname=carried --exit-on-error /tmp/carried.dump
  dropdb --username=postgres "$PGDATABASE"'

keycloak_ready() {
  [ "$(docker inspect --format '{{.State.Running}}' "$own_keycloak")" = true ] || fail "$1 stopped before it was ready"
  curl --silent --fail --max-time 5 --output /dev/null "$local_url/realms/$realm/.well-known/openid-configuration"
}
# prove_release <image> <what starts>: the image starts on the restored copy, on the hold's network and admin port and
# with the theme the hold mounted, config-cli applies the realm, the release serves what the old one held, and stops.
# The mounts are named here, since Docker refuses --volumes-from a container that holds a tmpfs, as the hold's does.
prove_release() {
  local image="$1" release="$2" started state
  docker run --detach --name "$own_keycloak" --network "$network" --network-alias keycloak \
    --env-file "$work/keycloak.env" --env KC_DB_URL_DATABASE=carried \
    --publish "127.0.0.1:${local_url##*:}:$keycloak_port" \
    --volume "$work/hold/theme:$theme_directory:ro" --tmpfs "$temporary_directory" \
    "$image" "${keycloak_arguments[@]}" >/dev/null
  started=$SECONDS
  until_true 420 "$release is ready" keycloak_ready "$release"
  echo "$release is ready after $((SECONDS - started)) s"
  docker run --rm --name "$own_config_cli" --network "$network" --env-file "$work/config-cli.env" \
    --volume "$repository_root/infrastructure/keycloak/master.yaml:$realms_directory/master.yaml:ro" \
    --volume "$repository_root/infrastructure/keycloak/realm.yaml:$realms_directory/realm.yaml:ro" \
    --entrypoint "${config_cli_command[0]}" "$config_cli_image" "${config_cli_command[@]:1}" \
    >"$work/config-cli.log" 2>&1 || {
    tail -n 40 "$work/config-cli.log"
    fail "config-cli failed against $release"
  }
  cp "$scratch/tokens-before" "$response_file"
  refresh_grant
  sign_in_with_password
  state="$(carried_state)"
  [ "$state" = "$state_before" ] || {
    diff <(echo "$state_before") <(echo "$state") || true
    fail "$release holds other keys, person or groups than the old release held"
  }
  push_authorization
  [ "$par_status" = 404 ] ||
    fail "$release answered the pushed authorization request with $par_status, not 404, as with the feature off"
  echo "$release takes config-cli, the refresh token from before and the password, holds the same keys, person and" \
    "groups and refuses the pushed authorization request with $par_status"
  docker stop -t 60 "$own_keycloak" >/dev/null
  docker rm "$own_keycloak" >/dev/null
}

prove_release "$new_image" "the new release on the restored copy"
prove_release "$old_image" "the old release on the database the new one migrated"
prove_release "$new_image" "the new release once more"

# EOF on its stdin ends the hold, which removes all it created.
exec 3>&-
wait "$hold_pid" || true
hold_pid=""
[ "$(tail -n 1 "$work/hold.out")" = "HOLD ENDED" ] || fail "the old tree's hold did not end cleanly: $(cat "$work/hold.out")"
echo "$new_image carries the database of $old_image forward, and $old_image takes it back"
