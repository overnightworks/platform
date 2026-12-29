#!/usr/bin/env bash
# Spec: PD-19.
# the_account_holds_light_or_dark_and_hands_it_over.sh: a person's choice of light or dark in the realm of REALM_FILE, as
# config-cli applied it. The account holds at most light or dark; an app's ID token carries what is stored; no app
# client's ordinary token carries a right at the account, neither the audience account nor a role of it, and the account
# API refuses it reading and writing: not the token of the code exchange, of a refresh before or after a write, of a
# refresh that asks WRITE_SCOPE or of an exchange without a scope. No client and not the realm has WRITE_SCOPE by
# default; each app client writes the choice and nothing else with the token its exchange of the ordinary one for
# WRITE_SCOPE yields, which holds that right; a token of AGENTS_CLIENT neither reads nor writes it; and the account page
# offers it with its words. Each line of output names its rows. Prints names and outcomes, never a token, a secret or a
# password; the throwaway person and client are deleted on every exit.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
# shellcheck source=admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_api.sh"

person=theme-person
password_client=theme-password-grant
scratch="$(mktemp -d "$RUNNER_TEMP/theme-cells.XXXXXX")"
password_file="$scratch/password"
subject_file="$scratch/subject-token"
# shellcheck source=sign_in.sh
source "$(dirname "${BASH_SOURCE[0]}")/sign_in.sh"
remove_throwaways() {
  delete_person "$person"
  delete_client "$password_client"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

mapfile -t app_clients < <(file_app_clients)
[ "${#app_clients[@]}" -gt 0 ] || fail "$REALM_FILE declares no app client"
openssl rand -hex 24 | tr -d '\n' >"$password_file"
mask_secret "$(<"$password_file")"
create_person "$person" '{"locale": ["de"], "agent_owner": ["admin-set"], "share_with_agents": ["yes"]}'
person_id="$(person_id "$person")"
create_password_client "$password_client"

account_url="$local_url/realms/$realm/account/"
# account_with_theme <token> <JSON list>: the account as the token reads it, with the choice set to the list.
account_with_theme() { account_of "$1" | jq --argjson theme "$2" 'del(.userProfileMetadata) | .attributes.theme = $theme'; }
# write_theme <token> <JSON list> [<reading token>]: the write of an app that reads the account, with the writing token
# unless another is named, and sends it back with the choice set; prints the status.
write_theme() {
  account_with_theme "${3:-$1}" "$2" | http_status "$1" --header 'Content-Type: application/json' --data @- "$account_url"
}
# admin_write_theme <JSON list>: an administrator's write of the person with the choice set to the list; prints the status.
admin_write_theme() {
  admin GET "$realm/users/$person_id" | jq --argjson theme "$1" '.attributes.theme = $theme' |
    http_status "$(admin_token)" --request PUT --header 'Content-Type: application/json' --data @- \
      "$local_url/admin/realms/$realm/users/$person_id"
}
# expect_stored <JSON list> <what happened>: the choice the administrator reads is the list.
expect_stored() {
  local stored
  stored="$(admin GET "$realm/users/$person_id" | jq --compact-output '.attributes.theme // []')"
  [ "$stored" = "$1" ] || fail "$2: the account holds $stored, not $1"
}

# M1: the person's and an administrator's writes, through the account and the admin API.
own_token="$(person_token "$password_client" "$person")"
for actor in "the person" "an administrator"; do
  # write_as_actor <JSON list>: the write of the actor; prints the status.
  write_as_actor() {
    if [ "$actor" = "the person" ]; then write_theme "$own_token" "$1"; else admin_write_theme "$1"; fi
  }
  expect_stored '[]' "before $actor writes"
  for value in light dark; do
    status="$(write_as_actor "[\"$value\"]")"
    [ "$status" = 204 ] || fail "M1: $actor setting $value got $status, not 204"
    expect_stored "[\"$value\"]" "M1: $actor setting $value"
    echo "M1: $actor sets $value and the account holds it"
  done
  for refused in '["blue"]' '["LIGHT"]' '["light","dark"]'; do
    status="$(write_as_actor "$refused")"
    [ "$status" = 400 ] || fail "M1: $actor writing $refused got $status, not 400"
    expect_stored '["dark"]' "M1: $actor writing $refused"
    echo "M1: $actor writing $refused is refused with 400 and the account keeps dark"
  done
  status="$(write_as_actor '[]')"
  [ "$status" = 204 ] || fail "M1: $actor removing the choice got $status, not 204"
  expect_stored '[]' "M1: $actor removing the choice"
  echo "M1: $actor removes the choice and the account holds none"
done

# expect_no_right <rows> <what the token is from> <token>: the token names neither the audience account nor a role of it,
# and the account API answers it 401 reading and writing, which leaves the person as they were. The write sends the choice
# the account does not hold, in the body a token with the right reads.
expect_no_right() {
  local rows="$1" from="$2" token="$3" held status stored attempt='["dark"]' reading_token
  held="$(claims_of "$token" | jq --compact-output '{aud: ([.aud // empty] | flatten), account: .resource_access.account}')"
  jq --exit-status '(.aud | index("account")) == null and .account == null' >/dev/null <<<"$held" ||
    fail "$rows: the access token of $client ($from) holds $held"
  stored="$(admin GET "$realm/users/$person_id" | jq --compact-output '.attributes.theme // []')"
  [ "$stored" != "$attempt" ] || attempt='["light"]'
  status="$(http_status "$token" "$account_url")"
  [ "$status" = 401 ] || fail "$rows: reading the account with the access token of $client ($from) got $status, not 401"
  reading_token="$(person_token "$password_client" "$person")"
  status="$(write_theme "$token" "$attempt" "$reading_token")"
  [ "$status" = 401 ] || fail "$rows: writing the account with the access token of $client ($from) got $status, not 401"
  expect_stored "$stored" "$rows: the write with the access token of $client ($from)"
  [ "$(others_of)" = "$before" ] || fail "$rows: the write with the access token of $client ($from) changed the person"
  echo "$rows: the access token of $client ($from) has neither the audience account nor a role of it, gets 401 reading and writing the account, and the account is unchanged"
}
# access_token_of_answer: the access token of the last answer.
access_token_of_answer() { jq --exit-status --raw-output .access_token "$response_file"; }
# exchange_for_write: the access token of the last answer, exchanged by its client for the write's scope; sets exchanged
# to the token of the answer.
exchange_for_write() {
  jq --exit-status --join-output .access_token "$response_file" >"$subject_file"
  exchange "$client" "$secret_file" "$subject_file" --data "scope=$WRITE_SCOPE"
  [ "$exchange_status" = 200 ] ||
    fail "R2: the exchange of $client for $WRITE_SCOPE got $exchange_status '$(exchange_error)', not 200"
  exchanged="$(jq --raw-output .access_token "$scratch/exchange-answer")"
}
# check_exchanged: the last exchanged token is the client's for the account alone, holds the right and the scope, ends
# with its subject token or at most a second later, and comes without a refresh token.
check_exchanged() {
  local claims subject
  claims="$(claims_of "$exchanged")"
  subject="$(claims_of "$(<"$subject_file")")"
  jq --exit-status --arg client "$client" --arg scope "$WRITE_SCOPE" --argjson subject "$subject" '([.aud] | flatten) == ["account"]
    and .azp == $client and (.resource_access.account.roles // [] | index("manage-account") != null)
    and (.scope | split(" ") | index($scope) != null) and .exp - $subject.exp <= 1' >/dev/null <<<"$claims" &&
    [ "$(jq 'has("refresh_token")' "$scratch/exchange-answer")" = false ] ||
    fail "R2: the exchanged token of $client is $(jq --compact-output --argjson subject "$subject" \
      '{aud, azp, account_roles: .resource_access.account.roles, scope, outlives_subject_by: (.exp - $subject.exp)}' <<<"$claims")"
}
# others_of: the person as the administrator reads them, but for the choice.
others_of() { admin GET "$realm/users/$person_id" | jq --sort-keys 'del(.attributes.theme)'; }
# expect_id_claim <JSON of the claim, or "no claim"> <what happened>: the ID token of the last answer.
expect_id_claim() {
  local held
  held="$(claims_of "$(jq --raw-output .id_token "$response_file")" |
    jq --compact-output 'if has("theme") then .theme else "no claim" end')"
  [ "$held" = "$1" ] || fail "M2: $2: the ID token of $client holds $held as theme, not $1"
  echo "A6, M2, R4: $2, the ID token of $client holds $1"
}
before="$(others_of)"
jq --exit-status '.firstName == "Probe" and .lastName == "Person" and .attributes.locale == ["de"]
  and .attributes.agent_owner == ["admin-set"] and .attributes.share_with_agents == ["yes"]' >/dev/null <<<"$before" ||
  fail "M6: the person lacks the names, language, agent_owner or share_with_agents, so keeping them would prove nothing"

# M2, M4, M6 and A1 to A6: no ordinary token of an app holds a right, its exchanged token writes, and each next refresh
# carries the new state.
for client_id in "${app_clients[@]}"; do
  use_client "$client_id"
  sign_in
  exchange_code
  expect_no_right "A1, A2" "code exchange" "$(access_token_of_answer)"
  expect_id_claim '"no claim"' "with no choice stored"
  refresh_grant
  expect_no_right "A1, A2" "refresh grant" "$(access_token_of_answer)"
  while IFS='|' read -r change stored claim; do
    exchange_for_write
    check_exchanged
    echo "A6, R2: the exchange of $client for $WRITE_SCOPE answers 200 with its token for the account alone, the role manage-account and the scope, no refresh token and no later expiry than the subject token's by more than 1 s"
    status="$(write_theme "$exchanged" "$stored")"
    [ "$status" = 204 ] || fail "M4: the $change with the exchanged token of $client got $status, not 204"
    expect_stored "$stored" "M4: the $change with the exchanged token of $client"
    echo "A6, M4, R3: the $change with the exchanged token of $client answers 204 and the account holds $stored"
    [ "$(others_of)" = "$before" ] || fail "M6: the $change of $client changed more than the choice"
    echo "A6, M6, R3: after the $change every other field of the person reads back equal through the admin API"
    refresh_grant
    expect_id_claim "$claim" "after the $change the next refresh"
    expect_no_right A3 "the refresh after the $change" "$(access_token_of_answer)"
  done <<'CHANGES'
write of light|["light"]|"light"
write of dark|["dark"]|"dark"
removal|[]|"no claim"
CHANGES
  # A4: the two other ways to a new token from what the app holds.
  access_token_of_answer >"$subject_file"
  exchange "$client" "$secret_file" "$subject_file"
  [ "$exchange_status" = 200 ] || fail "A4: the exchange of $client without a scope got $exchange_status '$(exchange_error)', not 200"
  expect_no_right A4 "an exchange without a scope" "$(jq --exit-status --raw-output .access_token "$scratch/exchange-answer")"
  refresh_grant --data-urlencode "scope=openid $WRITE_SCOPE"
  expect_no_right A4 "a refresh that asks openid $WRITE_SCOPE" "$(access_token_of_answer)"
done

# R7: the scope is asked for, never given: it is a default scope of no client and not of the realm.
client_holders="$(admin GET "$realm/clients" |
  jq --raw-output --arg scope "$WRITE_SCOPE" '[.[] | select(.defaultClientScopes // [] | index($scope) != null) | .clientId] | join(" ")')"
realm_holder="$(admin GET "$realm/default-default-client-scopes" |
  jq --raw-output --arg scope "$WRITE_SCOPE" '.[] | select(.name == $scope) | "the realm"')"
[ -z "$client_holders$realm_holder" ] || fail "R7: $WRITE_SCOPE is a default scope of $client_holders $realm_holder"
echo "R7: no client of the live realm has $WRITE_SCOPE as a default scope, and neither does the realm"

# M8: the sign-in of a person's own agents, with every scope it may ask for, reads and writes nothing.
# A fresh token of the person: the one of M1 may have outlived the realm's access token lifespan by now.
own_token="$(person_token "$password_client" "$person")"
[ "$(write_theme "$own_token" '["dark"]')" = 204 ] || fail "M8: the person could not set dark"
use_client "$AGENTS_CLIENT"
sign_in
exchange_code
for token_name in access_token id_token; do
  [ "$(claims_of "$(jq --raw-output ".$token_name" "$response_file")" | jq 'has("theme")')" = false ] ||
    fail "M8: the $token_name of $client holds theme"
done
echo "M8: neither the access nor the ID token of $client holds theme"
agents_token="$(jq --raw-output .access_token "$response_file")"
read_status="$(http_status "$agents_token" "$account_url")"
write_status="$(write_theme "$agents_token" '["light"]' "$own_token")"
case "$read_status:$write_status" in 40[13]:40[13]) ;;
  *) fail "M8: the token of $client got $read_status reading and $write_status writing the account, not 401 or 403" ;;
esac
expect_stored '["dark"]' "M8: the write with the token of $client"
echo "M8: the token of $client gets $read_status reading and $write_status writing the account, which keeps dark"

# M9: what the account page is built from, and the blank value it sends to take the choice away.
declared="$(yq --exit-status --output-format json '.userProfile.attributes[] | select(.name == "theme")' "$REALM_FILE")"
listed="$(account_of "$own_token" | jq --exit-status '.userProfileMetadata.attributes[] | select(.name == "theme")')" ||
  fail "M9: the account's metadata does not list theme"
jq --exit-status --argjson declared "$declared" '.required == false and .readOnly == false and .multivalued == false
  and .annotations.inputType != null and .annotations.inputType == $declared.annotations.inputType
  and .displayName == $declared.displayName
  and .annotations.inputOptionLabels == $declared.annotations.inputOptionLabels
  and (.validators.options.options | length == 2) and .validators.options.options == $declared.validations.options.options' \
  >/dev/null <<<"$listed" || fail "M9: the account's metadata lists theme as $(jq --compact-output . <<<"$listed")"
echo "M9: the metadata lists theme, not required and not read-only, with its input type, two entries and label keys"
mapfile -t text_keys < <(jq --raw-output '[.displayName, .annotations.inputOptionLabels[]]
  | .[] | ltrimstr("${") | rtrimstr("}")' <<<"$listed")
[ "${#text_keys[@]}" = 3 ] || fail "M9: the metadata names ${#text_keys[@]} texts, not the field and its two entries"
mapfile -t languages < <(yq '.supportedLocales[]' "$REALM_FILE" | sorted_list)
[ "${#languages[@]}" -gt 0 ] &&
  [ "${languages[*]}" = "$(yq '.messageBundles | keys | .[]' "$REALM_FILE" | sorted_list | paste -sd ' ' -)" ] ||
  fail "M9: $REALM_FILE supports the languages '${languages[*]}', which are not the ones messageBundles holds"
for language in "${languages[@]}"; do
  served="$(curl --silent --show-error --fail "$local_url/resources/$realm/account/$language")"
  for text_key in "${text_keys[@]}"; do
    expected="$(BUNDLE="$language" KEY="$text_key" yq --exit-status '.messageBundles[strenv(BUNDLE)][strenv(KEY)]' "$REALM_FILE")" ||
      fail "M9: $REALM_FILE holds no $language text for $text_key"
    actual="$(jq --raw-output --arg key "$text_key" '.[] | select(.key == $key) | .value' <<<"$served")"
    [ "$actual" = "$expected" ] || fail "M9: the account page answers $text_key in $language with '$actual', not '$expected'"
    echo "M9: the account page answers $text_key in $language with the text of $REALM_FILE"
  done
done
for value in light dark; do
  [ "$(write_theme "$own_token" "[\"$value\"]")" = 204 ] || fail "M9: the person could not set $value"
  status="$(write_theme "$own_token" '[""]')"
  [ "$status" = 204 ] || fail "M9: a blank write over $value got $status, not 204"
  expect_stored '[]' "M9: a blank write over $value"
  echo "M9: a write sending theme blank over $value answers 204 and the account holds none"
done
