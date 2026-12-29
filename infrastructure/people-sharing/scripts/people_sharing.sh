#!/bin/sh
# The poll loop of people-sharing (docs/people-sharing.md): it reads the realm through the Admin API as the client
# CLIENT_ID and writes the list to LIST_FILE by rename, only after every part of one read answered whole. A read that
# fails writes nothing, so the last list ages out at its valid_until, and the next read signs in anew. It keeps account
# ids and flags in memory and prints counts and the failed step, never an id, a username or an e-mail.
set -eu
# Each of these comes from the container's env, which jq reads as env.<name>.
: "${KEYCLOAK_URL:?}" "${REALM:?}" "${CLIENT_ID:?}" "${CLIENT_SECRET_FILE:?}" "${AGENTS_ATTRIBUTE:?}" "${LIST_FILE:?}"

renew_at=0
printed=""
# As PID 1 the shell ignores a TERM it does not trap, and the pod's stop would wait out its grace period.
trap 'exit 0' TERM

say() { echo "people-sharing: $1"; }

# request <curl argument>...: one call of Keycloak, bounded in time; a status of 400 or higher fails it.
request() { curl --silent --show-error --fail --max-time 5 "$@"; }

# get <path below the realm's admin API>: the answer's body; the token goes in on stdin, never as an argument.
get() {
  printf 'Authorization: Bearer %s\n' "$token" | request --header @- "$KEYCLOAK_URL/admin/realms/$REALM/$1"
}

# field <jq filter> <JSON>: the filter's value of the JSON, failing when it gives none. jq's own message is dropped, as
# it can quote a value.
field() { printf '%s' "$2" | jq --exit-status --raw-output "$1" 2>/dev/null; }

# sign_in: a token of the realm, held until 30 seconds before it ends, with the issuer it names and the id of /agents,
# which is looked up once per token. When it fails, failed_step says which of the two did.
sign_in() {
  [ "$(date +%s)" -lt "$renew_at" ] && return 0
  failed_step="the sign-in failed"
  signed_in_at=$(date +%s)
  answer=$(request --data grant_type=client_credentials --data-urlencode "client_id=$CLIENT_ID" \
    --data-urlencode "client_secret@$CLIENT_SECRET_FILE" "$KEYCLOAK_URL/realms/$REALM/protocol/openid-connect/token") ||
    return 1
  token=$(field .access_token "$answer") || return 1
  lifetime=$(field .expires_in "$answer") || return 1
  issuer=$(field 'split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson | .iss' "\"$token\"") || return 1
  failed_step="the group /agents was not read"
  group=$(get group-by-path/agents) || return 1
  agents_group=$(field .id "$group") || return 1
  renew_at=$((signed_in_at + lifetime - 30))
}

# listing <path and query> <jq filter>: the filter's lines of a whole listing, asked for in one answer, since pages skip
# an entry that stays throughout when the realm changes between two of them. max=-1 lifts Keycloak's default of 100.
listing() {
  answer=$(get "$1&max=-1") || return 1
  field 'type == "array"' "$answer" >/dev/null || return 1
  printf '%s' "$answer" | jq --compact-output "$2" 2>/dev/null
}

# read_realm: one read of the realm, written to LIST_FILE only when the profile holds the served attribute, the listing
# holds as many distinct accounts as the count, each with exactly yes, and /agents' members were listed, each with a
# name and, when there are any, at least one a service account.
read_realm() {
  started=$(date +%s)
  sign_in || { say "$failed_step"; return 1; }
  profile=$(get users/profile) && names=$(field '[.attributes[].name]' "$profile") ||
    { say "the user profile was not read"; return 1; }
  field 'any(.[]; . == env.AGENTS_ATTRIBUTE)' "$names" >/dev/null ||
    { say "the realm's user profile lacks the attribute $AGENTS_ATTRIBUTE"; return 1; }
  # The listing and its count take the same search, so the names of accounts without a yes are never fetched.
  search="q=$AGENTS_ATTRIBUTE:yes"
  # The shell's own message is dropped, as it can quote the answer.
  count=$(get "users/count?$search") && [ "$count" -ge 0 ] 2>/dev/null ||
    { say "the accounts at yes were not counted"; return 1; }
  listed=$(listing "users?$search&briefRepresentation=false" '.[] | {id, choice: .attributes[env.AGENTS_ATTRIBUTE]}') ||
    { say "the accounts at yes were not listed"; return 1; }
  # Only a service account of /agents is an agent account, and Keycloak's member listing tells one by its name alone,
  # service-account-<client id>. Each member is [id, whether it is one], null without a name; no name is kept.
  members=$(listing "groups/$agents_group/members?briefRepresentation=true" \
    '.[] | [.id, (.username | if type == "string" then test("^service-account-[A-Za-z0-9_-]+$") else null end)]') ||
    { say "the members of /agents were not listed"; return 1; }
  # A text in place of the list names what is wrong with the read.
  list=$(printf '%s\n%s\n' "$listed" "$members" | jq --null-input --compact-output --arg issuer "$issuer" \
    --argjson started "$started" --argjson count "$count" '
    [inputs] as $read
    | [$read[] | objects] as $listed
    | [$read[] | arrays] as $members
    | ($listed | map(.id) | unique) as $agents
    | ([$members[] | select(.[1] == true) | .[0]] | unique) as $service_accounts
    | if any($listed[]; .choice != ["yes"]) then "a listed account does not hold exactly yes"
      elif ($agents | length) != $count then "the listing holds \($agents | length) accounts and its count \($count)"
      elif any($members[]; .[1] == null) then "a member of /agents has no name"
      elif $members != [] and $service_accounts == [] then "no member of /agents is a service account"
      else {version: 1, issuer: $issuer, valid_until: ($started + 60 | todate), agents: $agents, public: [],
        agent_accounts: $service_accounts}
      end' 2>/dev/null) || { say "the list could not be built"; return 1; }
  if problem=$(field 'strings' "$list"); then
    say "$problem"
    return 1
  fi
  { printf '%s\n' "$list" >"$LIST_FILE.next" && mv "$LIST_FILE.next" "$LIST_FILE"; } ||
    { say "the list was not written"; return 1; }
  # Only a changed count is printed, so that a read every five seconds does not fill the log.
  counts=$(field '"\(.agents | length) accounts at yes, \(.agent_accounts | length) agent accounts"' "$list")
  others=$(printf '%s\n' "$members" | jq --slurp 'map(select(.[1] == false) | .[0]) | unique | length')
  counts="$counts, $others other members of /agents"
  [ "$counts" = "$printed" ] || say "listed $counts"
  printed=$counts
}

while :; do
  if ! read_realm; then
    renew_at=0
    printed=""
  fi
  # The five seconds between reads that docs/people-sharing.md states.
  sleep 5
done
