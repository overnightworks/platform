# shellcheck shell=bash
# Sourced by the scripts under tests/keycloak/ that call Keycloak's admin REST API and token endpoint from the runner,
# through a port-forward, which no NetworkPolicy sees. It needs namespace, REALM_FILE and RUNNER_TEMP; it sets realm,
# forward_pid, local_url and keycloak, and an EXIT trap that ends the forward, which a script with its own trap keeps.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# mask_secret <value>: tells Actions to hide the value in its logs; outside Actions the command would print it.
mask_secret() { [ -z "${GITHUB_ACTIONS:-}" ] || echo "::add-mask::$1"; }

realm="$(yq '.realm' "$REALM_FILE")"
keycloak="$(kubectl -n "$namespace" get deployment keycloak -o json)"
keycloak_env() { NAME="$1" yq -p json '.spec.template.spec.containers[0].env[] | select(.name == strenv(NAME))' <<<"$keycloak"; }
read -r secret_name secret_key < <(keycloak_env KC_BOOTSTRAP_ADMIN_CLIENT_SECRET |
  yq '.valueFrom.secretKeyRef | .name + " " + .key')
read -r admin_client < <(keycloak_env KC_BOOTSTRAP_ADMIN_CLIENT_ID | yq '.value')
# The secret lives in a file so curl posts it from there, never from its command line.
admin_secret_file="$RUNNER_TEMP/keycloak-admin-secret"
(umask 077 && kubectl -n "$namespace" get secret "$secret_name" \
  -o go-template="{{index .data \"$secret_key\" | base64decode}}" >"$admin_secret_file")
mask_secret "$(<"$admin_secret_file")"

forward_log="$RUNNER_TEMP/keycloak-forward.log"
timeout 20m kubectl -n "$namespace" port-forward --address 127.0.0.1 service/keycloak :8080 >"$forward_log" 2>&1 &
forward_pid=$!
trap 'kill "$forward_pid" 2>/dev/null || true; rm -f -- "$admin_secret_file"' EXIT
timeout 30 bash -c 'until grep -q "^Forwarding from 127.0.0.1:" "$0"; do sleep 1; done' "$forward_log" ||
  fail "the port-forward to Keycloak did not start: $(<"$forward_log")"
local_url="http://127.0.0.1:$(sed -n 's/^Forwarding from 127.0.0.1:\([0-9]*\) .*/\1/p' "$forward_log" | head -n 1)"

admin_token() {
  curl --silent --show-error --fail --data grant_type=client_credentials --data-urlencode "client_id=$admin_client" \
    --data-urlencode "client_secret@$admin_secret_file" "$local_url/realms/master/protocol/openid-connect/token" |
    jq --raw-output .access_token
}
# bearer_curl <token> <curl argument>...: curl with the token's header read from a process substitution, so the token
# stands in no command line and no file.
bearer_curl() {
  local token="$1"
  shift
  curl --header @<(printf 'Authorization: Bearer %s\n' "$token") "$@"
}
# http_status <token> <curl argument>...: the status of a JSON request that carries the token; the body goes to the file
# answer under scratch, which the caller sets. Without the Accept header the account path serves its web console.
http_status() {
  bearer_curl "$1" --silent --output "$scratch/answer" --write-out '%{http_code}' --header 'Accept: application/json' \
    "${@:2}"
}
# admin <method> <path> [<JSON body or @file>]: one admin REST call with a fresh token; prints the answer's body.
admin() {
  local body=()
  [ "$#" -lt 3 ] || body=(--data "$3")
  bearer_curl "$(admin_token)" --silent --show-error --fail --request "$1" \
    --header 'Content-Type: application/json' "${body[@]}" "$local_url/admin/realms/$2"
}
# person_id <username>: the id of the person of the username.
person_id() { admin GET "$realm/users?exact=true&username=$1" | jq --raw-output '.[0].id'; }
# create_person <username> <attributes as JSON>: a person with the password of the file password_file names, no required
# action and every profile field set; the body with the password goes through a file.
create_person() {
  local body_file status=0
  body_file="$(mktemp "$RUNNER_TEMP/create-person.XXXXXX")"
  jq --null-input --arg username "$1" --argjson attributes "$2" --rawfile password "$password_file" \
    '{username: $username, enabled: true, email: ($username + "@example.invalid"), emailVerified: true,
      firstName: "Probe", lastName: "Person", attributes: $attributes,
      credentials: [{type: "password", value: $password, temporary: false}]}' >"$body_file"
  admin POST "$realm/users" "@$body_file" >/dev/null || status=$?
  rm -f -- "$body_file"
  [ "$status" = 0 ] || return "$status"
  # A create adds the realm's default actions whatever it names, so only an update clears the terms.
  admin PUT "$realm/users/$(person_id "$1")" '{"requiredActions": []}' >/dev/null
}
# create_password_client <clientId> [<JSON of the fields that differ>]: a throwaway client a person signs in to with
# the password grant, public unless a field says otherwise.
create_password_client() {
  local differing="${2:-}"
  admin POST "$realm/clients" "$(jq --null-input --arg id "$1" --argjson differing "${differing:-null}" '{clientId: $id,
    publicClient: true, directAccessGrantsEnabled: true, standardFlowEnabled: false,
    defaultClientScopes: ["basic", "profile", "email", "roles", "groups"], optionalClientScopes: []} + $differing')" >/dev/null
}
# delete_person <username>: for an exit trap: deletes the throwaway person, if one stands. A failure is a warning, so the
# trap goes on.
delete_person() {
  local id
  id="$(admin GET "$realm/users?exact=true&username=$1" | jq --raw-output '.[0].id // empty')" &&
    { [ -z "$id" ] || admin DELETE "$realm/users/$id"; } || echo "::warning::the throwaway user $1 was not deleted"
}
# delete_client <clientId>: delete_person for a throwaway client.
delete_client() {
  local id
  id="$(admin GET "$realm/clients?clientId=$1" | jq --raw-output '.[0].id // empty')" &&
    { [ -z "$id" ] || admin DELETE "$realm/clients/$id"; } || echo "::warning::the throwaway client $1 was not deleted"
}
# person_token <clientId> <username>: a person's password grant through the client; prints the access token.
person_token() {
  curl --silent --show-error --fail --data grant_type=password --data-urlencode "client_id=$1" \
    --data-urlencode "username=$2" --data-urlencode "password@$password_file" \
    "$local_url/realms/$realm/protocol/openid-connect/token" | jq --raw-output .access_token
}
# exchange <client> <secret file> <subject token file> [<curl argument>...]: the client's standard token exchange; sets
# exchange_status and leaves the answer in exchange-answer under scratch, neither ever printed.
exchange() {
  exchange_status="$(curl --silent --show-error --output "$scratch/exchange-answer" --write-out '%{http_code}' \
    --data grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
    --data subject_token_type=urn:ietf:params:oauth:token-type:access_token \
    --data-urlencode "client_id=$1" --data-urlencode "client_secret@$2" --data-urlencode "subject_token@$3" \
    "${@:4}" "$local_url/realms/$realm/protocol/openid-connect/token")"
}
exchange_error() { jq --raw-output '.error // ""' "$scratch/exchange-answer"; }
# account_write <token> <username> <first name> <attributes as JSON> <answer file>: the person's write of the own account
# through the account API, with the fields create_person set but for the first name; prints the status.
account_write() {
  bearer_curl "$1" --silent --output "$5" --write-out '%{http_code}' --header 'Accept: application/json' \
    --request POST --header 'Content-Type: application/json' --data "$(jq --null-input --arg username "$2" --arg first "$3" \
      --argjson attributes "$4" '{username: $username, email: ($username + "@example.invalid"), firstName: $first,
        lastName: "Person", attributes: $attributes}')" "$local_url/realms/$realm/account/"
}
# account_of <token>: the person's own account with the metadata of its user profile.
account_of() {
  bearer_curl "$1" --silent --show-error --fail --header 'Accept: application/json' \
    "$local_url/realms/$realm/account/?userProfileMetadata=true"
}
# group_id_of <group path>: the id of the group at the path; fails when the realm holds none.
group_id_of() { admin GET "$realm/group-by-path$1" | jq --exit-status --raw-output .id; }
# members_of <group path>: the usernames of all members, sorted, space-separated.
members_of() {
  admin GET "$realm/groups/$(group_id_of "$1")/members?max=1000" | jq --raw-output '[.[].username] | sort | join(" ")'
}
# jwt_part <1|2> <token>: the decoded JSON of the token's header (1) or claims (2).
jwt_part() {
  cut -d . -f "$1" <<<"$2" | tr '_-' '/+' | awk '{ while (length($0) % 4) $0 = $0 "="; print }' | base64 --decode
}
# rerun_config_cli: deletes the finished Job and lets Flux run it again; returns once it completed.
rerun_config_cli() {
  kubectl -n "$namespace" delete job config-cli --wait --timeout=2m
  flux reconcile kustomization "$namespace" --timeout=10m
  kubectl -n "$namespace" wait job/config-cli --for=condition=Complete --timeout=10m
}
# client_secret_to_file <clientId> <file>: the client's secret as realm.yaml names it, read from the Secret keycloak under
# the key the Job config-cli took it from, straight into the file; masked in Actions' logs.
client_secret_to_file() {
  local secret_variable key
  secret_variable="$(CLIENT="$1" yq '.clients[] | select(.clientId == strenv(CLIENT)) | .secret' "$REALM_FILE" |
    sed 's/^$(env:\(.*\))$/\1/')"
  key="$(kubectl -n "$namespace" get job/config-cli -o json | NAME="$secret_variable" yq -p json \
    '.spec.template.spec.containers[0].env[] | select(.name == strenv(NAME)) | .valueFrom.secretKeyRef.key')"
  kubectl -n "$namespace" get secret keycloak -o go-template="{{index .data \"$key\" | base64decode}}" >"$2"
  mask_secret "$(<"$2")"
}
# live_client_secret_to_file <clientId> <file>: the secret the live client holds, straight into the file; masked in
# Actions' logs. Fails when the client holds none.
live_client_secret_to_file() {
  local uuid
  uuid="$(admin GET "$realm/clients?clientId=$1" | jq --raw-output '.[0].id')"
  admin GET "$realm/clients/$uuid/client-secret" | jq --exit-status --join-output '.value // empty' >"$2" ||
    fail "the live client $1 holds no secret"
  mask_secret "$(<"$2")"
}
# put_changed <admin path of a client or user> <jq filter> [<jq argument>...]: writes back the representation the filter
# changes; it goes through a file, since a confidential client's holds its secret. An attribute the filter leaves out
# stays, so one is removed by setting it to null.
put_changed() {
  local path="$1" filter="$2" body_file status
  shift 2
  body_file="$(mktemp "$RUNNER_TEMP/put-changed.XXXXXX")"
  admin GET "$path" | jq "$@" "$filter" >"$body_file" && admin PUT "$path" "@$body_file" >/dev/null
  status=$?
  rm -f -- "$body_file"
  return "$status"
}
# set_enabled <admin path of a client or user> <true|false>
set_enabled() { put_changed "$1" '.enabled = $enabled' --argjson enabled "$2"; }
# sorted_list: the words of stdin, one per line, in byte order.
sorted_list() { tr ' ' '\n' | grep . | LC_ALL=C sort; }
# file_groups_of <username>: the groups REALM_FILE gives the user, sorted, one per line.
file_groups_of() { USER="$1" yq '.users[] | select(.username == strenv(USER)) | .groups[]' "$REALM_FILE" | sorted_list; }
# file_scope_audiences <scope>: the audiences REALM_FILE's mappers of the client scope add, sorted, one per line; a
# scope without such a mapper has none.
file_scope_audiences() {
  SCOPE="$1" yq '.clientScopes[] | select(.name == strenv(SCOPE)) | .protocolMappers[]
    | select(.protocolMapper == "oidc-audience-mapper") | .config."included.custom.audience" // .config."included.client.audience"' \
    "$REALM_FILE" | { sorted_list || true; }
}
# file_app_clients: the clients of the apps in REALM_FILE, sorted, one per line: a person signs in to them with the
# standard flow and they hold a secret.
file_app_clients() {
  yq '.clients[] | select(.standardFlowEnabled != false and .publicClient != true) | .clientId' "$REALM_FILE" | LC_ALL=C sort
}
# file_account_scopes: the client scopes to which REALM_FILE maps a role of the client account, one per line.
file_account_scopes() { yq '.clientScopeMappings.account[].clientScope' "$REALM_FILE"; }
