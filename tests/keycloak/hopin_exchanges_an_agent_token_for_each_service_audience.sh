#!/usr/bin/env bash
# hopin_exchanges_an_agent_token_for_each_service_audience.sh: EXCHANGING_CLIENT of REALM_FILE, as config-cli applied it,
# trades the mcp-hopin token of the agent client AGENT_CLIENT for a token of its own with each scope of EXCHANGE_SCOPES
# (space-separated, each adding one service's audience), which names that service's audience and no other service's. The
# app clients a person signs in to with a secret, and no other, may exchange a token; no other client, scope, subject,
# subject token or switch-off lets the agent's token through, but for a scope that holds a role of the account, whose
# token the account API refuses; and a person who signs in to any client gets, with no scope and with each optional scope
# that holds no role of the account, a token with no role and no audience but the ones REALM_FILE's mappers of the scope
# asked for add. The cells that name no service run for the first scope only. A line that proves a row names it. Prints
# names and outcomes, never a token or a secret; every throwaway user and client is deleted on every exit.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
agent="$AGENT_CLIENT"
exchanger="$EXCHANGING_CLIENT"
refused_exchanger="$REFUSED_CLIENT"
exchange_scopes="$EXCHANGE_SCOPES"
exchange_scope="${exchange_scopes%% *}"
# shellcheck source=admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_api.sh"

person=p2-exchange-person
password_client=p2-exchange-password
scratch="$(mktemp -d "$RUNNER_TEMP/p2-exchange-cells.XXXXXX")"
password_file="$scratch/password"
agent_secret_file="$scratch/agent-secret"
exchanger_secret_file="$scratch/exchanger-secret"
refused_secret_file="$scratch/refused-secret"
subject_file="$scratch/subject-token"
# shellcheck source=sign_in.sh
source "$(dirname "${BASH_SOURCE[0]}")/sign_in.sh"
# Admin paths of what the cell switches off or changes, set once they exist, so the exit restores them.
agent_path=""
account_path=""
exchanger_path=""
removed_membership_path=""
remove_throwaways() {
  delete_person "$person"
  delete_client "$password_client"
  # A switch-off left by a failing step must not outlive the cell.
  local switched_off
  for switched_off in "$agent_path" "$account_path" "$exchanger_path"; do
    [ -z "$switched_off" ] || set_enabled "$switched_off" true || echo "::warning::$switched_off was not re-enabled"
  done
  [ -z "$agent_path" ] || put_changed "$agent_path" '.attributes["access.token.lifespan"] = null' ||
    echo "::warning::the token lifespan of $agent was not restored"
  [ -z "$removed_membership_path" ] || admin PUT "$removed_membership_path" ||
    echo "::warning::$removed_membership_path was not restored"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

# audience_of <scope>: the one service audience the scope adds.
audience_of() {
  SCOPE="$1" yq --exit-status '.clientScopes[] | select(.name == strenv(SCOPE)) | .protocolMappers[].config."included.client.audience"
    | select(. != null)' "$REALM_FILE"
}
app_clients="$(file_app_clients | paste -sd ' ' -)"
exchange_enabled_in_file="$(yq '[.clients[] | select(.attributes."standard.token.exchange.enabled" == "true") | .clientId]
  | sort | join(" ")' "$REALM_FILE")"
[ "$exchange_enabled_in_file" = "$app_clients" ] ||
  fail "R8: $REALM_FILE enables the standard token exchange for '$exchange_enabled_in_file', not for '$app_clients'"
mcp_audience="$(yq --exit-status '.clientScopes[] | select(.name == "mcp-hopin") | .protocolMappers[]
  | select(.name == "mcp-hopin-audience") | .config."included.custom.audience"' "$REALM_FILE")"
file_groups="$(file_groups_of "service-account-$agent")"
for scope in $exchange_scopes; do
  for needed in /apps/hopin "/services/$(audience_of "$scope")"; do
    grep -qxF "$needed" <<<"$file_groups" || fail "$REALM_FILE does not put the service account of $agent into $needed"
  done
done
# The scopes the file offers the exchanging client, and every other scope it declares.
offered_scopes="$(CLIENT="$exchanger" yq '.clients[] | select(.clientId == strenv(CLIENT))
  | ((.defaultClientScopes // []) + (.optionalClientScopes // []))[]' "$REALM_FILE" | sorted_list)"
for scope in $exchange_scopes; do
  grep -qxF "$scope" <<<"$offered_scopes" || fail "$REALM_FILE does not offer $scope to $exchanger"
done
other_scopes="$(yq '.clientScopes[].name' "$REALM_FILE" | grep -vxFf <(printf '%s\n' "$offered_scopes"))" ||
  fail "$REALM_FILE declares no scope that $exchanger is not offered"
account_scopes="$(file_account_scopes)"
[ -n "$account_scopes" ] || fail "$REALM_FILE maps no scope to a role of the account"

client_secret_to_file "$agent" "$agent_secret_file"
client_secret_to_file "$exchanger" "$exchanger_secret_file"
client_secret_to_file "$refused_exchanger" "$refused_secret_file"
openssl rand -hex 24 | tr -d '\n' >"$password_file"
mask_secret "$(<"$password_file")"

live_exchangers="$(admin GET "$realm/clients" |
  jq --raw-output '[.[] | select(.attributes["standard.token.exchange.enabled"] == "true") | .clientId] | sort | join(" ")')"
[ "$live_exchangers" = "$app_clients" ] || fail "R8: the live realm lets '$live_exchangers' exchange, not '$app_clients'"
agent_path="$realm/clients/$(admin GET "$realm/clients?clientId=$agent" | jq --raw-output '.[0].id')"
account_path="$realm/users/$(admin GET "$agent_path/service-account-user" | jq --raw-output .id)"
exchanger_path="$realm/clients/$(admin GET "$realm/clients?clientId=$exchanger" | jq --raw-output '.[0].id')"
echo "R8: the file and the live realm let exactly $app_clients exchange a token"

token_endpoint="$local_url/realms/$realm/protocol/openid-connect/token"
# agent_token [<curl argument>...]: the agent's client-credentials token into subject_file; prints the status.
agent_token() {
  local status
  status="$(curl --silent --show-error --output "$scratch/answer" --write-out '%{http_code}' --data grant_type=client_credentials \
    --data-urlencode "client_id=$agent" --data-urlencode "client_secret@$agent_secret_file" "$@" "$token_endpoint")"
  [ "$status" != 200 ] || jq --raw-output .access_token "$scratch/answer" | tr -d '\n' >"$subject_file"
  echo "$status"
}
# exchanged_token: the access token of the last exchange's answer.
exchanged_token() { jq --raw-output .access_token "$scratch/exchange-answer"; }
# expect_refusal <description> <status> <error>
expect_refusal() {
  [ "$exchange_status" = "$2" ] && [ "$(exchange_error)" = "$3" ] &&
    [ "$(jq 'has("access_token")' "$scratch/exchange-answer")" = false ] ||
    fail "$1 got $exchange_status '$(exchange_error)', not $2 $3"
  echo "$1 is refused with $2 $3"
}

# service_cells <scope>: the scope's exchange, the refusal of an app client the token does not name, a person's token
# and the membership of the service's group.
service_cells() {
  local scope="$1" other_scope service_audience service_group other_audiences=""
  service_audience="$(audience_of "$scope")"
  service_group="/services/$service_audience"
  for other_scope in $exchange_scopes; do
    [ "$other_scope" = "$scope" ] || other_audiences+=" $(audience_of "$other_scope")"
  done
  # The exchange: the agent's own sub and groups, hopin's authorized party, the scope's service as the only service audience,
  # an expiry at most a second after the subject token's.
  [ "$(agent_token --data scope=mcp-hopin)" = 200 ] || fail "$agent's grant with scope=mcp-hopin was refused"
  subject_claims="$(jwt_part 2 "$(<"$subject_file")")"
  exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$scope"
  [ "$exchange_status" = 200 ] || fail "$exchanger's exchange of $agent's mcp-hopin token got $exchange_status '$(exchange_error)'"
  [ "$(jq --raw-output '[.issued_token_type, .token_type, has("refresh_token")] | join(" ")' "$scratch/exchange-answer")" = \
    "urn:ietf:params:oauth:token-type:access_token Bearer false" ] ||
    fail "the exchange response is not a Bearer access token without a refresh token"
  exchanged_claims="$(jwt_part 2 "$(exchanged_token)")"
  exchanged() { jq --raw-output "$1" <<<"$exchanged_claims"; }
  [ "$(exchanged .azp)" = "$exchanger" ] || fail "the exchanged token's azp is not $exchanger"
  [ "$(exchanged .sub)" = "$(jq --raw-output .sub <<<"$subject_claims")" ] || fail "the exchanged token's sub is not the agent's"
  [ "$(exchanged '[.aud] | flatten | index("'"$service_audience"'") != null')" = true ] ||
    fail "the exchanged token's aud does not hold $service_audience"
  for other_audience in $other_audiences; do
    [ "$(exchanged '[.aud] | flatten | index("'"$other_audience"'") == null')" = true ] ||
      fail "the exchanged token for $scope names $other_audience"
  done
  [ "$(exchanged '[.aud] | flatten | index("'"$mcp_audience"'") == null')" = true ] ||
    fail "the exchanged token still names the MCP audience $mcp_audience"
  [ "$(exchanged '.groups | sort | join(" ")')" = "${file_groups//$'\n'/ }" ] ||
    fail "the exchanged token's groups are '$(exchanged '.groups | sort | join(" ")')', not the file's '${file_groups//$'\n'/ }'"
  expiry_gap="$(jq --null-input --argjson exchanged "$exchanged_claims" --argjson subject "$subject_claims" '$exchanged.exp - $subject.exp')"
  [ "$expiry_gap" -le 1 ] || fail "the exchanged token outlives the subject token by $expiry_gap s"
  echo "A9, R10: $exchanger's exchange of $agent's mcp-hopin token with scope=$scope: azp $exchanger, the agent's sub, aud $service_audience and no other service, groups '${file_groups//$'\n'/ }', expiry at most 1 s after the subject's"

  # The refusals. The token names no audience of another app client, which is the issuer's own refusal of its exchange.
  exchange "$refused_exchanger" "$refused_secret_file" "$subject_file" --data "scope=$scope"
  expect_refusal "A9, R9: $refused_exchanger's exchange of the same token" 403 access_denied

  join_group "$service_group"
  member_claims="$(person_claims)"
  [ "$(jq '[.aud] | flatten | index("'"$exchanger"'") == null' <<<"$member_claims")" = true ] ||
    fail "a person's token names $exchanger in its audience"
  [ "$(jq --arg audience "$service_audience" '([.aud] | flatten | index($audience)) == null and ((.resource_access // {}) | has($audience) | not)' \
    <<<"$member_claims")" = true ] || fail "the token of a member of $service_group names $service_audience without asking for it"
  exchange "$exchanger" "$exchanger_secret_file" "$scratch/person-token" --data "scope=$scope"
  expect_refusal "the exchange of a person's token" 403 access_denied
  member_scoped_claims="$(person_claims --data "scope=$scope")"
  [ "$(jq --arg audience "$service_audience" '[.aud] | flatten | index($audience) != null' <<<"$member_scoped_claims")" = true ] ||
    fail "a person's sign-in with scope=$scope does not name $service_audience"
  admin DELETE "$person_membership_path"
  [ "$(audience_and_roles "$member_claims")" = "$(audience_and_roles "$(person_claims)")" ] ||
    fail "the audiences or roles of a person's sign-in depend on $service_group"
  [ "$(audience_and_roles "$member_scoped_claims")" = "$(audience_and_roles "$(person_claims --data "scope=$scope")")" ] ||
    fail "the audiences or roles of a person's sign-in with scope=$scope depend on $service_group"
  echo "a person's audiences and roles are the same in and out of $service_group, with and without scope=$scope"

  # The exchanged token names the service's group only while the principal is in it, which is all the realm adds: the
  # service decides by the group.
  removed_membership_path="$account_path/groups/$group_id"
  admin DELETE "$removed_membership_path"
  [ "$(agent_token --data scope=mcp-hopin)" = 200 ] || fail "$agent's grant outside $service_group was refused"
  exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$scope"
  [ "$exchange_status" = 200 ] || fail "the exchange of $agent's token outside $service_group got $exchange_status '$(exchange_error)'"
  [ "$(jwt_part 2 "$(exchanged_token)" | jq --arg group "$service_group" '.groups | index($group) == null')" = true ] ||
    fail "the exchanged token names $service_group though $agent is not in it"
  admin PUT "$removed_membership_path"
  removed_membership_path=""
  echo "the exchanged token names $service_group only while $agent is in it"
}

# A person's token issued to another client holds no hopin audience, so hopin cannot exchange it either. Keycloak grants
# no role or scope for a service's group, so a person's token is the same in and out of it at every client: the service
# decides by the group.
create_person_body() {
  jq --null-input --arg username "$person" --rawfile password "$password_file" \
    '{username: $username, enabled: true, email: ($username + "@example.invalid"), emailVerified: true,
      firstName: "Probe", lastName: "Person", credentials: [{type: "password", value: $password, temporary: false}]}'
}
# create_member: the throwaway person in the realm; sets person_id.
create_member() {
  create_person_body >"$scratch/body"
  admin POST "$realm/users" "@$scratch/body" >/dev/null
  rm -f -- "$scratch/body"
  # A create adds the realm's default actions whatever it names, so only an update clears the terms.
  person_id="$(admin GET "$realm/users?exact=true&username=$person" | jq --raw-output '.[0].id')"
  admin PUT "$realm/users/$person_id" '{"requiredActions": []}' >/dev/null
}
# join_group <group path>: the person into the group; sets group_id and person_membership_path.
join_group() {
  group_id="$(admin GET "$realm/group-by-path$1" | jq --raw-output .id)"
  person_membership_path="$realm/users/$person_id/groups/$group_id"
  admin PUT "$person_membership_path" >/dev/null
}
create_member
# The throwaway client has the scopes presentator signs a person in with that matter here: the roles scope, and the service
# audiences as optional ones.
create_password_client "$password_client" "$(jq --null-input --arg scopes "$exchange_scopes" \
  '{optionalClientScopes: ($scopes | split(" "))}')"
# person_claims <curl argument>...: a person's password grant at the throwaway client; the access token goes to
# person-token, the claims to stdout.
person_claims() {
  curl --silent --show-error --fail --output "$scratch/person-answer" --data grant_type=password \
    --data-urlencode "client_id=$password_client" --data-urlencode "username=$person" \
    --data-urlencode "password@$password_file" "$@" "$token_endpoint" || return
  jq --raw-output .access_token "$scratch/person-answer" | tr -d '\n' >"$scratch/person-token"
  jwt_part 2 "$(<"$scratch/person-token")"
}
# audience_and_roles <claims>: the claims a role or a scope would change, as a service's group must not. A token without
# an audience has none, not a null one.
audience_and_roles() {
  jq --compact-output 'def roles: if . == null then null else .roles |= sort end;
    {aud: ([.aud // empty] | flatten | sort), realm_access: (.realm_access | roles),
     resource_access: ((.resource_access // {}) | map_values(roles))}' <<<"$1"
}
for exchange_service_scope in $exchange_scopes; do
  service_cells "$exchange_service_scope"
done

for other_scope in $other_scopes; do
  exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$other_scope"
  expect_refusal "$exchanger's exchange for the scope $other_scope, which the file does not offer it" 400 invalid_scope
done
# A token that was altered, or that has run out, is no subject either.
tamper_signature() {
  local token signature first
  token="$(<"$1")"
  signature="${token##*.}"
  first="${signature:0:1}"
  printf '%s.%s%s' "${token%.*}" "$([ "$first" = A ] && echo B || echo A)" "${signature:1}"
}
[ "$(agent_token --data scope=mcp-hopin)" = 200 ] || fail "$agent's grant with scope=mcp-hopin was refused"
# A scope that holds a role of the account is one hopin gets for an agent's token too; the account API takes that token
# from nobody, since no session stands behind it.
for account_scope in $account_scopes; do
  exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$account_scope"
  [ "$exchange_status" = 200 ] ||
    fail "R11: $exchanger's exchange of $agent's token for $account_scope got $exchange_status '$(exchange_error)'"
  account_status="$(http_status "$(exchanged_token)" "$local_url/realms/$realm/account/")"
  [ "$account_status" = 401 ] || fail "R11: the account API answered $account_status to that token, not 401"
  echo "A9, R11: $exchanger's exchange of $agent's mcp-hopin token with scope=$account_scope answers 200, and the account API answers that token 401"
done
tamper_signature "$subject_file" >"$scratch/tampered-token"
exchange "$exchanger" "$exchanger_secret_file" "$scratch/tampered-token" --data "scope=$exchange_scope"
expect_refusal "the exchange of a token with a changed signature" 400 invalid_request
# A negative lifespan puts the token's expiry in the past when it is minted.
put_changed "$agent_path" '.attributes["access.token.lifespan"] = "-5"'
[ "$(agent_token --data scope=mcp-hopin)" = 200 ] || fail "$agent's grant with a lifespan of -5 s was refused"
put_changed "$agent_path" '.attributes["access.token.lifespan"] = null'
[ "$(jwt_part 2 "$(<"$subject_file")" | jq '.exp < now')" = true ] || fail "the token minted with a lifespan of -5 s is not expired"
exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$exchange_scope"
expect_refusal "the exchange of an expired token" 400 invalid_request
[ "$(agent_token)" = 200 ] || fail "$agent's grant without a scope was refused"
exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$exchange_scope"
expect_refusal "the exchange of $agent's token asked without mcp-hopin" 403 access_denied

# A switch-off of the exchanging client, the agent client or its service account stops the exchange of a token minted
# before.
[ "$(agent_token --data scope=mcp-hopin)" = 200 ] || fail "$agent's grant with scope=mcp-hopin was refused"
while IFS='|' read -r switched_off description status error; do
  set_enabled "${!switched_off}" false
  exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$exchange_scope"
  expect_refusal "$description" "$status" "$error"
  set_enabled "${!switched_off}" true
done < <(printf '%s|%s|%s|%s\n' \
  exchanger_path "a disabled $exchanger's exchange" 401 invalid_client \
  agent_path "the exchange of a token of the disabled $agent" 400 invalid_request \
  account_path "the exchange of a token of $agent's disabled service account" 400 invalid_request)
exchange "$exchanger" "$exchanger_secret_file" "$subject_file" --data "scope=$exchange_scope"
[ "$exchange_status" = 200 ] || fail "after re-enabling, $exchanger's exchange got $exchange_status '$(exchange_error)'"
echo "re-enabled, $exchanger's exchange answers 200"

# A person's token at every client that signs one in carries no role, and no audience but those of the scopes asked for.
# The person holds the realm's default roles, so a client that passes roles on would show them.
[ "$(person_claims | jq '(.resource_access // {}) | length > 0')" = true ] ||
  fail "A5: the person holds no role that a token could carry"
for signing_client in $(yq '.clients[] | select(.standardFlowEnabled != false) | .clientId' "$REALM_FILE"); do
  use_client "$signing_client"
  asked_scopes="$(jq --raw-output --arg account "$account_scopes" \
    '(.optionalClientScopes // []) - ($account | split("\n")) | join(" ")' <<<"$entry")"
  for asked_scope in "" $asked_scopes; do
    scope="openid${asked_scope:+ $asked_scope}"
    sign_in
    exchange_code
    claims="$(claims_of "$(jq --exit-status --raw-output .access_token "$response_file")")"
    expected_audiences="$([ -z "$asked_scope" ] || file_scope_audiences "$asked_scope" | jq --raw-input . | jq --slurp --compact-output .)"
    jq --exit-status --argjson audiences "${expected_audiences:-[]}" \
      '([.aud // empty] | flatten | sort) == ($audiences | sort) and .realm_access == null and .resource_access == null' \
      >/dev/null <<<"$claims" ||
      fail "A5: a person's sign-in at $signing_client with scope '$scope' gives $(audience_and_roles "$claims"), not no role and the audiences ${expected_audiences:-[]}"
  done
  echo "A5: a person's sign-in at $signing_client with no scope${asked_scopes:+ and with each of $asked_scopes} gives no role and no audience but those of the scopes asked for"
done
