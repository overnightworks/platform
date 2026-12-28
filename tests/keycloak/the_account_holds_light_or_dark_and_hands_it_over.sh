#!/usr/bin/env bash
# Spec: PD-19.
# the_account_holds_light_or_dark_and_hands_it_over.sh: a person's choice of light or dark in the realm of REALM_FILE, as
# config-cli applied it. The account holds at most light or dark; an app's ID token carries what is stored; an app's own
# token for the person writes it and nothing else; every app client's token carries the right for that write, the
# audience account with its role manage-account; a token of AGENTS_CLIENT neither reads nor writes it; and the account
# page offers it with its words. Each line of output names its row. Prints names and outcomes, never a token, a secret or
# a password; the throwaway person and client are deleted on every exit.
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
# shellcheck source=sign_in.sh
source "$(dirname "${BASH_SOURCE[0]}")/sign_in.sh"
remove_throwaways() {
  local id
  id="$(admin GET "$realm/users?exact=true&username=$person" | jq --raw-output '.[0].id // empty')" || id=""
  [ -z "$id" ] || admin DELETE "$realm/users/$id" || echo "::warning::the throwaway user $person was not deleted"
  id="$(admin GET "$realm/clients?clientId=$password_client" | jq --raw-output '.[0].id // empty')" || id=""
  [ -z "$id" ] || admin DELETE "$realm/clients/$id" ||
    echo "::warning::the throwaway client $password_client was not deleted"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

# The clients of the apps: a person signs in to them with the standard flow and they hold a secret.
mapfile -t app_clients < <(yq '.clients[] | select(.standardFlowEnabled != false and .publicClient != true) | .clientId' "$REALM_FILE")
[ "${#app_clients[@]}" -gt 0 ] || fail "$REALM_FILE declares no app client"
openssl rand -hex 24 | tr -d '\n' >"$password_file"
mask_secret "$(<"$password_file")"
create_person "$person" '{"locale": ["de"], "agent_owner": ["admin-set"], "share_with_agents": ["yes"]}'
person_id="$(person_id "$person")"
create_password_client "$password_client"

account_url="$local_url/realms/$realm/account/"
# account_with_theme <token> <JSON list>: the account as the token reads it, with the choice set to the list.
account_with_theme() { account_of "$1" | jq --argjson theme "$2" 'del(.userProfileMetadata) | .attributes.theme = $theme'; }
# write_theme <token> <JSON list>: the write of an app that reads the account and sends it back with the choice set;
# prints the status.
write_theme() {
  account_with_theme "$1" "$2" | http_status "$1" --header 'Content-Type: application/json' --data @- "$account_url"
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

lacking=()
# check_right <grant>: the access token of the last answer names account as an audience and holds its role manage-account.
check_right() {
  local lacks
  lacks="$(claims_of "$(jq --raw-output .access_token "$response_file")" | jq --raw-output '[
      (select([.aud] | flatten | index("account") == null) | "the audience account"),
      (select(.resource_access.account.roles // [] | index("manage-account") == null) | "the role manage-account")]
    | join(" and ")')"
  if [ -n "$lacks" ]; then
    lacking+=("$client ($1) lacks $lacks")
    echo "M5: the access token of $client ($1) lacks $lacks"
  else
    echo "M5: the access token of $client ($1) holds the audience account and the role manage-account"
  fi
}
for client_id in "${app_clients[@]}"; do
  use_client "$client_id"
  sign_in
  exchange_code
  check_right "code exchange"
  refresh_grant
  check_right "refresh grant"
done
[ "${#lacking[@]}" = 0 ] || fail "M5: an app's token cannot write the person's account: ${lacking[*]}"

# M2, M4 and M6: one app writes with its own token from the refresh grant, and each next refresh carries the new state.
# others_of: the person as the administrator reads them, but for the choice.
others_of() { admin GET "$realm/users/$person_id" | jq --sort-keys 'del(.attributes.theme)'; }
# expect_id_claim <JSON of the claim, or "no claim"> <what happened>: the ID token of the last answer.
expect_id_claim() {
  local held
  held="$(claims_of "$(jq --raw-output .id_token "$response_file")" |
    jq --compact-output 'if has("theme") then .theme else "no claim" end')"
  [ "$held" = "$1" ] || fail "M2: $2: the ID token of $client holds $held as theme, not $1"
  echo "M2: $2, the ID token of $client holds $1"
}
use_client "${app_clients[0]}"
sign_in
exchange_code
expect_id_claim '"no claim"' "with no choice stored"
before="$(others_of)"
jq --exit-status '.firstName == "Probe" and .lastName == "Person" and .attributes.locale == ["de"]
  and .attributes.agent_owner == ["admin-set"] and .attributes.share_with_agents == ["yes"]' >/dev/null <<<"$before" ||
  fail "M6: the person lacks the names, language, agent_owner or share_with_agents, so keeping them would prove nothing"
refresh_grant
while IFS='|' read -r change stored claim; do
  status="$(write_theme "$(jq --raw-output .access_token "$response_file")" "$stored")"
  [ "$status" = 204 ] || fail "M4: the $change with the token of $client got $status, not 204"
  expect_stored "$stored" "M4: the $change with the token of $client"
  echo "M4: the $change with the token of $client from the refresh grant answers 204 and the account holds $stored"
  [ "$(others_of)" = "$before" ] || fail "M6: the $change changed more than the choice"
  echo "M6: after the $change every other field of the person reads back equal through the admin API"
  refresh_grant
  expect_id_claim "$claim" "after the $change the next refresh"
done <<'CHANGES'
write of light|["light"]|"light"
write of dark|["dark"]|"dark"
removal|[]|"no claim"
CHANGES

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
write_status="$(account_with_theme "$own_token" '["light"]' |
  http_status "$agents_token" --header 'Content-Type: application/json' --data @- "$account_url")"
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
