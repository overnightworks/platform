#!/usr/bin/env bash
# access_tokens_hold_no_profile_or_email_claim.sh: a person signs in to every client of REALM_FILE with the standard
# flow (authorization code with PKCE, then a refresh grant), and no access token holds a claim that a mapper of the live
# scopes profile and email names, while the ID tokens keep the identity the apps read, the account's language and its
# choice of light or dark, and the tokens for a service keep their audience, subject, authorized party and groups; each
# client whose service account the file gives realm roles has exactly those in its live realm scope mappings; and the
# introspection of LOGIN_CLIENT's token by SERVICE_CLIENT, which that token names, with the service's own secret, hands out
# no claim of profile or email and no audience of the account, and as username Keycloak's own field, the account's. Prints
# names and outcomes, never a token, a claim value, a secret or a password; the throwaway person is deleted on every exit.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
# shellcheck source=admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_api.sh"

person="token-claims-person"
scratch="$(mktemp -d "$RUNNER_TEMP/token-claims-cells.XXXXXX")"
password_file="$scratch/password"
# shellcheck source=sign_in.sh
source "$(dirname "${BASH_SOURCE[0]}")/sign_in.sh"
remove_throwaways() {
  delete_person "$person"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

# A client without full scope gets a realm role only from its scope mappings, so a workload keeps its roles only if each
# is mapped to its client.
workload_clients="$(yq '.users[] | select(has("serviceAccountClientId") and has("realmRoles")) | .serviceAccountClientId' "$REALM_FILE")"
[ -n "$workload_clients" ] || fail "$REALM_FILE gives no service account a realm role"
for client_id in $workload_clients; do
  file_roles="$(CLIENT="$client_id" yq '.users[] | select(.serviceAccountClientId == strenv(CLIENT)) | .realmRoles | sort | join(" ")' "$REALM_FILE")"
  client_uuid="$(admin GET "$realm/clients?clientId=$client_id" | jq --raw-output '.[0].id')"
  mapped_roles="$(admin GET "$realm/clients/$client_uuid/scope-mappings/realm" | jq --raw-output '[.[].name] | sort | join(" ")')"
  [ "$mapped_roles" = "$file_roles" ] ||
    fail "R13: the realm scope mappings of $client_id are '$mapped_roles', not its service account's '$file_roles'"
  echo "R13: the realm scope mappings of $client_id hold exactly $mapped_roles"
done

# The claims the live scopes' mappers write, and a count to compare with the file's, so a scope that lost its mappers
# cannot make the check below vacuous. A full-name mapper writes the claim name.
mapper_models=""
for scope in profile email; do
  scope_id="$(admin GET "$realm/client-scopes" | jq --raw-output --arg scope "$scope" '.[] | select(.name == $scope) | .id')"
  [ -n "$scope_id" ] || fail "the realm $realm holds no client scope $scope"
  mapper_models+="$(admin GET "$realm/client-scopes/$scope_id/protocol-mappers/models" | jq --compact-output '.[]')"$'\n'
done
claim_names="$(jq --slurp --compact-output '[.[] | .config["claim.name"] // (select(.protocolMapper == "oidc-full-name-mapper") | "name")] | unique' <<<"$mapper_models")"
live_mappers="$(jq --slurp length <<<"$mapper_models")"
declared_mappers="$(yq '[.clientScopes[] | select(.name == "profile" or .name == "email") | .protocolMappers[]] | length' "$REALM_FILE")"
[ "$live_mappers" -gt 0 ] && [ "$live_mappers" = "$declared_mappers" ] ||
  fail "the live scopes profile and email hold $live_mappers mappers, $REALM_FILE declares $declared_mappers"
[ "$(jq length <<<"$claim_names")" = "$live_mappers" ] ||
  fail "the live mappers hold $live_mappers mappers but name $(jq length <<<"$claim_names") distinct claims"
echo "the live scopes profile and email hold $live_mappers mappers naming $(jq length <<<"$claim_names") claims"

# The scopes that add a service's audience, and the audience and group of each.
service_scopes="$(yq '.clientScopes[] | select(.protocolMappers[0].config."included.client.audience" != null) | .name' "$REALM_FILE")"
[ -n "$service_scopes" ] || fail "$REALM_FILE declares no scope that adds a service audience"
audience_of() {
  SCOPE="$1" yq --exit-status '.clientScopes[] | select(.name == strenv(SCOPE)) | .protocolMappers[0].config."included.client.audience"' "$REALM_FILE"
}
service_groups=""
for service_scope in $service_scopes; do
  service_groups+=" /services/$(audience_of "$service_scope")"
done
openssl rand -hex 24 | tr -d '\n' >"$password_file"
mask_secret "$(<"$password_file")"
create_person "$person" '{"locale": ["de"], "theme": ["dark"]}'
person_id="$(person_id "$person")"
for group in $service_groups $(yq '.groups[] | select(.name == "apps") | .subGroups[] | "/apps/" + .name' "$REALM_FILE"); do
  admin PUT "$realm/users/$person_id/groups/$(admin GET "$realm/group-by-path$group" | jq --raw-output .id)" >/dev/null
done
person_groups="$(admin GET "$realm/users/$person_id/groups" | jq --compact-output '[.[].path] | sort')"

# held_identity_claims: of the claims a profile or email mapper names, those the JSON on stdin holds, comma-separated.
held_identity_claims() {
  jq --raw-output --argjson names "$claim_names" 'keys as $keys | $names[] | select(. as $name | $keys | index($name))' |
    paste -sd, -
}
# check_access <label> <access token>: it holds no claim a profile or email mapper names.
check_access() {
  local held
  held="$(claims_of "$2" | held_identity_claims)"
  [ -z "$held" ] || fail "the access token of $client ($1) holds the claims: $held"
  echo "the access token of $client ($1) holds no claim of profile or email"
}
# check_id <label> <ID token> <expected claims word>...: the ID token holds each of them.
check_id() {
  local label="$1" claims missing
  claims="$(claims_of "$2")"
  shift 2
  missing="$(jq --raw-output --arg wanted "$*" '. as $held | $wanted | split(" ") | map(select(. as $name | $held | has($name) | not)) | join(",")' <<<"$claims")"
  [ -z "$missing" ] || fail "the ID token of $client ($label) lacks the claims: $missing"
  [ "$has_profile" = false ] || [ "$(jq --raw-output .theme <<<"$claims")" = dark ] ||
    fail "M2: the theme in the ID token of $client ($label) is not the stored dark"
  echo "the ID token of $client ($label) holds $*"
}
# check_service <label> <access token> <audience>: the audience, the person, the authorized party and the groups.
check_service() {
  jq --exit-status --arg audience "$3" --arg client "$client" --arg person "$person_id" --argjson groups "$person_groups" \
    '([.aud] | flatten | index($audience)) != null and .sub == $person and .azp == $client and (.groups | sort) == $groups' \
    >/dev/null <<<"$(claims_of "$2")" || fail "the access token of $client ($1) misses $3 as audience, the person, the client as azp or the groups"
  echo "A8, R14: the access token of $client ($1) names $3, the person, the client as azp and the person's groups"
}

for client_id in $(yq '.clients[] | select(.standardFlowEnabled != false) | .clientId' "$REALM_FILE"); do
  use_client "$client_id"
  # The service scopes the client may ask for.
  asked_service_scopes=""
  for service_scope in $service_scopes; do
    [ "$(jq --raw-output --arg scope "$service_scope" '(.optionalClientScopes // []) | index($scope) != null' <<<"$entry")" = false ] ||
      asked_service_scopes+=" $service_scope"
  done
  has_profile="$(jq --raw-output '(.defaultClientScopes // []) | index("profile") != null' <<<"$entry")"
  id_claims=(groups)
  [ "$has_profile" = false ] || id_claims+=(preferred_username locale theme)

  sign_in
  exchange_code
  access_token="$(jq --raw-output .access_token "$response_file")"
  check_access "code exchange" "$access_token"
  check_id "code exchange" "$(jq --raw-output .id_token "$response_file")" "${id_claims[@]}"
  for service_scope in $asked_service_scopes; do
    check_service "code exchange" "$access_token" "$(audience_of "$service_scope")"
  done
  refreshes="$(jq --raw-output '(.attributes["use.refresh.tokens"] // "true") != "false"' <<<"$entry")"
  if [ "$refreshes" = true ]; then
    refresh_grant
    access_token="$(jq --raw-output .access_token "$response_file")"
    check_access "refresh grant" "$access_token"
    check_id "refresh grant" "$(jq --raw-output .id_token "$response_file")" "${id_claims[@]}"
    for service_scope in $asked_service_scopes; do
      check_service "refresh grant" "$access_token" "$(audience_of "$service_scope")"
    done
  else
    echo "$client is declared without refresh tokens, so no refresh grant is made"
  fi
  [ "$has_profile" = false ] ||
    echo "M2, M3: every ID token of $client carries theme of the stored dark, and no access token does"

  # A service account's workload token: its realm role of the service, the client and the service's audience. The role
  # is the account's one that starts with the audience's service name.
  for service_scope in $asked_service_scopes; do
    service_audience="$(audience_of "$service_scope")"
    workload_role="$(CLIENT="service-account-$client" PREFIX="${service_audience%-service}-" yq '.users[] | select(.username == strenv(CLIENT))
      | .realmRoles[] | select(test("^" + strenv(PREFIX)))' "$REALM_FILE")"
    request_token --data grant_type=client_credentials --data "scope=$service_scope"
    jq --exit-status --arg role "$workload_role" --arg audience "$service_audience" --arg client "$client" \
      '(.realm_access.roles | index($role)) != null and .client_id == $client and ([.aud] | flatten | index($audience)) != null' \
      >/dev/null <<<"$(claims_of "$(jq --raw-output .access_token "$response_file")")" ||
      fail "the workload token of $client misses the role $workload_role, client_id or the audience $service_audience"
    echo "A8, R14: the workload token of $client holds the role $workload_role, its client_id and the audience $service_audience"
  done
done

# A7: what a service learns of a person by introspecting the token an app sends it.
use_client "$LOGIN_CLIENT"
sign_in
exchange_code
token_file="$scratch/introspected-token"
jq --exit-status --join-output .access_token "$response_file" >"$token_file"
live_client_secret_to_file "$SERVICE_CLIENT" "$secret_file"
status="$(curl --silent --show-error --output "$response_file" --write-out '%{http_code}' \
  --data-urlencode "client_id=$SERVICE_CLIENT" --data-urlencode "client_secret@$secret_file" \
  --data-urlencode "token@$token_file" "$base_url/token/introspect")"
[ "$status" = 200 ] || fail "A7: the introspection by $SERVICE_CLIENT answered $status, not 200"
username="$(admin GET "$realm/users/$person_id" | jq --raw-output .username)"
jq --exit-status --arg service "$SERVICE_CLIENT" '.active == true and ([.aud // empty] | flatten | index($service)) != null' \
  >/dev/null <"$response_file" || fail "A7: $SERVICE_CLIENT reads the token of $LOGIN_CLIENT as inactive or as not naming it"
held="$(held_identity_claims <"$response_file")"
[ -z "$held" ] || fail "A7: the introspection by $SERVICE_CLIENT hands out the claims: $held"
jq --exit-status --arg username "$username" '([.aud] | flatten | index("account")) == null and .username == $username' \
  >/dev/null <"$response_file" ||
  fail "A7: the introspection by $SERVICE_CLIENT names the audience account or a username other than the account's"
echo "A7: $SERVICE_CLIENT introspects the token of $LOGIN_CLIENT as active, with no claim of profile or email, theme among them, no audience account, and as username, Keycloak's own field, the account's"
