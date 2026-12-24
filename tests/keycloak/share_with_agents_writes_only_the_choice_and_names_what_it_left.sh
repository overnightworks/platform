#!/usr/bin/env bash
# Drive `mise run keycloak:share-with-agents` against a fake kubectl whose kcadm answers from fixed data: the write holds
# the five profile fields as read with the choice set and nothing else; a choice that stands is not written; a value
# other than yes and no, a name no person carries, a service account's name and a read before the write that fails, is
# empty or is another account's end with nothing changed; a failed write or read back names what may have been written;
# another field that reads back differently is named without its value and no run is offered; a signal to the mise run
# alone says whether something was written; and no run prints an account id.
# Usage: mise exec -- tests/keycloak/share_with_agents_writes_only_the_choice_and_names_what_it_left.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
task=keycloak:share-with-agents
# shellcheck source=task_cell.sh
source "$repository_root/tests/keycloak/task_cell.sh"

# The answers are what the task asks kcadm. FAKE_ACCOUNT is the person's account before a write and FAKE_READ_BACK after
# it. FAKE_FAILS is the step that fails: sign-in (every call is refused), read, read-empty, read-other-id, write,
# read-back or read-back-empty. FAKE_SIGNAL_AT is the call during which the mise run alone gets FAKE_SIGNAL: read, write
# or read-back. A refused call quotes the account's address, as kcadm's diagnostics can.
install_task_fake <<'ANSWERS'
refuse() {
  echo "HTTP request error for http://localhost:8080/admin/realms/hallucinai/users/ada-account-id [unauthorized]" >&2
  exit 1
}
signal_at() { [ "${FAKE_SIGNAL_AT:-}" != "$1" ] || interrupt_run "$FAKE_SIGNAL"; }
answer() {
  [ "$FAKE_FAILS" != sign-in ] || refuse
  case "$kcadm_arguments" in
    "get users --target-realm "*"--query search="*)
      answer_user_search <<'USERS'
ada-account-id|ada|no|ada@example.invalid
agent-account-id|service-account-agent-mozart|yes|
other-account-id|other|no|ghost
USERS
      ;;
    "get users/ada-account-id "*)
      if [ ! -e "$FAKE_STATE/written" ]; then
        signal_at read
        case "$FAKE_FAILS" in
          read) refuse ;;
          read-empty) ;;
          read-other-id) echo '{"id": "other-account-id", "username": "ada"}' ;;
          *) echo "$FAKE_ACCOUNT" ;;
        esac
      else
        signal_at read-back
        case "$FAKE_FAILS" in
          read-back) refuse ;;
          read-back-empty) ;;
          *) echo "$FAKE_READ_BACK" ;;
        esac
      fi ;;
    "update users/ada-account-id "*)
      signal_at write
      [ "$FAKE_FAILS" != write ] || refuse
      cat >"$FAKE_STATE/written" ;;
    *) return 1 ;;
  esac
}
ANSWERS

# account <attributes, or nothing for an account without any> [<first name>] [<enabled>]: a person's account as Keycloak
# answers it.
account() {
  local attributes=""
  [ -z "$1" ] || attributes=", \"attributes\": $1"
  echo "{\"id\": \"ada-account-id\", \"username\": \"ada\", \"email\": \"ada@example.invalid\", \"emailVerified\": true,
    \"firstName\": \"${2:-Ada}\", \"lastName\": \"Lovelace\", \"enabled\": ${3:-false},
    \"requiredActions\": [\"UPDATE_PASSWORD\", \"VERIFY_EMAIL\"]$attributes}"
}
# reordered <account>: the same account with its keys and lists in another order.
reordered() { yq -p json -o json 'sort_keys(..) | .requiredActions |= reverse' <<<"$1"; }
others='"agent_owner": ["someone"], "locale": ["de"]'

holds_no_id() {
  ! grep -qF -- account-id "$output_file" || { show_output; fail "$1 prints an account id"; }
}

# run_share <case name> <value> <account before> <account after> [<failing step>] [<username>]
run_share() {
  export FAKE_ACCOUNT="$3" FAKE_READ_BACK="$4" FAKE_FAILS="${5:-}"
  run_task "$1" "${6:-ada}" "$2"
  holds_no_id "$1"
}

# ends_on <line> <what it is>: the run's one line of the task is that line.
ends_on() {
  grep -qxF "$task: $1" "$output_file" || { show_output; fail "$2 does not end on '$1'"; }
  one_line "$2"
}

# body_is <attributes as JSON>: the write sends the five profile fields as read, with these attributes, and no other key.
body_is() {
  local expected
  expected="{\"username\": \"ada\", \"email\": \"ada@example.invalid\", \"firstName\": \"Ada\",
    \"lastName\": \"Lovelace\", \"attributes\": $1}"
  [ "$(yq -p json -o json -I0 'sort_keys(..)' "$FAKE_STATE/written")" = \
    "$(yq -p json -o json -I0 'sort_keys(..)' <<<"$expected")" ] ||
    { sed 's/^/  /' "$FAKE_STATE/written" >&2; fail "the write does not send the five profile fields with $1"; }
}

# written_and_read_back <case name> <value> <account before> <account after> <attributes sent> <what it is>
written_and_read_back() {
  run_share "$1" "$2" "$3" "$4"
  [ "$status" = 0 ] || { show_output; fail "$6 ended $status"; }
  ends_on "ada's share_with_agents is $2" "$6"
  body_is "$5"
  echo "$6 writes the five profile fields alone, reads back and ends 0"
}
written_and_read_back unset-to-yes yes "$(account "{$others}")" \
  "$(reordered "$(account "{$others, \"share_with_agents\": [\"yes\"]}")")" \
  "{$others, \"share_with_agents\": [\"yes\"]}" "an unset choice set to yes"
written_and_read_back yes-to-no no "$(account "{$others, \"share_with_agents\": [\"yes\"]}")" \
  "$(account "{$others, \"share_with_agents\": [\"no\"]}")" "{$others, \"share_with_agents\": [\"no\"]}" \
  "a yes set to no"
written_and_read_back no-attributes yes "$(account "")" "$(account '{"share_with_agents": ["yes"]}')" \
  '{"share_with_agents": ["yes"]}' "an account without any attribute"

stands="$(account "{$others, \"share_with_agents\": [\"yes\"]}")"
run_share stands yes "$stands" "$stands"
[ "$status" = 0 ] || { show_output; fail "a value that stands ended $status"; }
ends_on "ada's share_with_agents is already yes; nothing changed" "a value that stands"
[ ! -e "$FAKE_STATE/written" ] || fail "a value that stands was written"
echo "a value that stands is not written"

unset_account="$(account "{$others}")"
# refused <case name> <username> <value> <line, or nothing for mise's own refusal> <what it is> [<failing step>]
refused() {
  run_share "$1" "$3" "$unset_account" "$unset_account" "${6:-}" "$2"
  [ "$status" != 0 ] || { show_output; fail "$5 exited 0"; }
  [ -z "$4" ] || ends_on "$4; nothing changed" "$5"
  [ ! -e "$FAKE_STATE/written" ] || fail "$5 wrote"
  echo "$5 is refused before any write"
}
refused value-maybe ada maybe "" "a value other than yes and no"
refused value-upper ada YES "" "a value in upper case"
refused unknown-user nobody yes "no person named nobody in hallucinai" "an unknown username"
refused service-account service-account-agent-mozart yes \
  "no person named service-account-agent-mozart in hallucinai" "a service account"
refused sign-in ada yes "Keycloak cannot be signed in to or read" "a refused sign-in" sign-in
for failing in read read-empty read-other-id; do
  refused "$failing" ada yes "ada's account cannot be read" "a $failing before the write" "$failing"
done

written="written or possibly written: share_with_agents of ada; run again to complete it"
yes_account="$(account "{$others, \"share_with_agents\": [\"yes\"]}")"
# failed <case name> <account after> <failing step> <what failed> <what it is>
failed() {
  run_share "$1" yes "$unset_account" "$2" "$3"
  [ "$status" != 0 ] || { show_output; fail "$5 exited 0"; }
  ends_on "$4; $written" "$5"
  echo "$5 names what may have been written and to run again"
}
failed write-fails "$yes_account" write "ada's share_with_agents could not be written" "a failed write"
failed read-back-fails "$yes_account" read-back "ada's account cannot be read" "a failed read back"
failed read-back-empty "$yes_account" read-back-empty "ada's account cannot be read" "an empty read back"
failed other-choice "$(account "{$others, \"share_with_agents\": [\"no\"]}")" "" \
  "ada's share_with_agents did not read back as yes" "a read back with another choice"

# names_the_difference <case name> <account after> <line> <what it is>: the run of a yes over an unset choice ends on that
# line, offers no other run and prints no value of another field.
names_the_difference() {
  run_share "$1" yes "$unset_account" "$2"
  [ "$status" != 0 ] || { show_output; fail "$4 exited 0"; }
  ends_on "$3" "$4"
  ! grep -qE 'run again|Augusta|secret-number|someone' "$output_file" ||
    { show_output; fail "$4 offers another run or prints a value"; }
  echo "$4 is named without its value, and no run is offered"
}
names_the_difference differs \
  "$(account '{"locale": ["de"], "share_with_agents": ["yes"], "phone": ["secret-number"]}' Augusta true)" \
  "ada's share_with_agents is written as yes; the account differs from before in\
 attributes.agent_owner, attributes.phone, enabled, firstName" "another field that differs"
names_the_difference other-choice-differs "$(account "{$others, \"share_with_agents\": [\"no\"]}" Augusta)" \
  "ada's share_with_agents is possibly written but did not read back as yes; the account differs from before in\
 firstName" "another field that differs beside another choice"

export FAKE_ACCOUNT="$unset_account" FAKE_READ_BACK="$yes_account"
for signal in INT TERM HUP; do
  interrupted_run "$signal" read "nothing changed" ada yes
  holds_no_id "SIG$signal before the write"
  [ ! -e "$FAKE_STATE/written" ] || fail "SIG$signal before the write went on to write"
  for call in write read-back; do
    interrupted_run "$signal" "$call" "$written" ada yes
    holds_no_id "SIG$signal during the $call"
  done
  echo "SIG$signal to mise run alone says whether something was written"
done
for signal in HUP TERM; do
  read_back_run "$signal" ada yes
  holds_no_id "SIG$signal after the read back"
  [ -e "$FAKE_STATE/written" ] || fail "SIG$signal after the read back came before the write"
  echo "SIG$signal after the read back says that everything is written and ends with ${signal_status[$signal]}"
done
