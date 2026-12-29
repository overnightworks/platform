# shellcheck shell=bash
# Sourced by the scripts that call Keycloak's admin REST API and token endpoint: through admin_api.sh over its
# port-forward, and by the carry cell over the port its own containers publish. It needs local_url, realm,
# admin_client, admin_secret_file, RUNNER_TEMP and fail; it opens nothing and sets no trap.
# mask_secret <value>: tells Actions to hide the value in its logs; outside Actions the command would print it.
mask_secret() { [ -z "${GITHUB_ACTIONS:-}" ] || echo "::add-mask::$1"; }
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
# jwt_part <1|2> <token>: the decoded JSON of the token's header (1) or claims (2).
jwt_part() {
  cut -d . -f "$1" <<<"$2" | tr '_-' '/+' | awk '{ while (length($0) % 4) $0 = $0 "="; print }' | base64 --decode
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
