#!/usr/bin/env bash
# Drive `mise run keycloak:agent-owner` against a fake kubectl whose kcadm answers from fixed data: the owner write
# sends the five profile fields as read with agent_owner set and no enabled; and for the outcomes the
# cluster cannot arrange: a name no person carries, a service account's name (in any case) and a name that only
# another user's email carries are refused with nothing changed, a person whose username starts like a service
# account's is taken, the secret stands in no argument, an owner write or a callers group's creation that fails, or a
# group that does not read back, names exactly what was written, a missing /agent-callers is refused with nothing
# changed, a refused sign-in is named with nothing changed, a line its caller wrote to the same file before the task
# survives, and a signal to the mise run alone names what was written, or before the first write that nothing changed,
# and one after the read back says that everything is written; each ends the run with the signal's status.
# Usage: mise exec -- tests/keycloak/agent_owner_names_what_a_failed_write_left.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
task=keycloak:agent-owner
# shellcheck source=task_cell.sh
source "$repository_root/tests/keycloak/task_cell.sh"

# The answers are what the task asks kcadm. FAKE_OWNER_SET is "yes" when the agent's account already names the person, and
# FAKE_ACCOUNT is the account before that; FAKE_FAILS is the step that fails: sign-in (every call is refused), parent,
# owner, create or read-back.
# FAKE_SIGNAL_AT is the call during which the mise run alone gets FAKE_SIGNAL: read, before the first write, or owner,
# the first write.
install_task_fake <<'ANSWERS'
answer() {
  if [ "$FAKE_FAILS" = sign-in ]; then echo "Invalid client or Invalid client credentials [unauthorized_client]" >&2; exit 1; fi
  case "$kcadm_arguments" in
    "get clients --target-realm "*"--query clientId="*)
      [ "${FAKE_SIGNAL_AT:-}" != read ] || interrupt_run "$FAKE_SIGNAL"
      echo agent-client-id ;;
    "get clients/agent-client-id/service-account-user "*) echo agent-account-id ;;
    "get users --target-realm "*"--query search="*)
      answer_user_search <<'USERS'
person-id|service-account-someone|no|
agent-account-id|service-account-agent-mozart|yes|
other-person-id|other|no|ghost
USERS
      ;;
    "get users/agent-account-id "*)
      if [ "$FAKE_OWNER_SET" = yes ] || [ -e "$FAKE_STATE/owner-written" ]; then
        echo '{"id": "agent-account-id", "attributes": {"agent_owner": ["person-id"]}}'
      else echo "${FAKE_ACCOUNT:-{\"id\": \"agent-account-id\", \"attributes\": {\}\}}"; fi ;;
    "update users/agent-account-id "*)
      [ "${FAKE_SIGNAL_AT:-}" != owner ] || interrupt_run "$FAKE_SIGNAL"
      [ "$FAKE_FAILS" != owner ] || exit 1
      cat >"$FAKE_STATE/owner-written" ;;
    "get group-by-path/agent-callers "*) [ "$FAKE_FAILS" != parent ] || exit 1; echo callers-id ;;
    "get groups/callers-id/children "*"--offset 0 "*)
      [ "$FAKE_FAILS" = read-back ] || [ ! -e "$FAKE_STATE/group-created" ] || echo person-id ;;
    "get groups/callers-id/children "*) ;;
    "create groups/callers-id/children "*)
      [ "$FAKE_FAILS" != create ] || exit 1
      cat >"$FAKE_STATE/group-created" ;;
    *) return 1 ;;
  esac
}
ANSWERS

# run_owner <case name> <username> <owner set: yes|no> [<failing step>]: run_task for the agent agent-mozart.
run_owner() {
  export FAKE_OWNER_SET="$3" FAKE_FAILS="${4:-}"
  run_task "$1" agent-mozart "$2"
}

# refused_unchanged <case name> <username> <what it is> [<reason> <failing step>]: the task refuses before any write
# with that reason, without one as no person.
refused_unchanged() {
  local reason="${4:-no person named }"
  run_owner "$1" "$2" no "${5:-}"
  [ "$status" != 0 ] || { show_output; fail "$3 exited 0"; }
  grep --quiet "$reason.*nothing changed" "$output_file" ||
    { show_output; fail "$3 was not refused with '$reason' and nothing changed"; }
  [ ! -e "$FAKE_STATE/owner-written" ] || fail "$3 changed agent_owner"
  echo "$3 is refused before any write, nothing changed"
}
refused_unchanged unknown-user nobody "an unknown username"
refused_unchanged email-only ghost "a name only another user's email carries"
refused_unchanged service-account service-account-agent-mozart "a service account"
refused_unchanged service-account-upper SERVICE-ACCOUNT-AGENT-MOZART "a service account in upper case"
refused_unchanged parent-missing service-account-someone "a missing /agent-callers" \
  "holds no /agent-callers or Keycloak cannot be signed in to or read" parent
refused_unchanged sign-in service-account-someone "a refused sign-in" \
  "keycloak:agent-owner: Keycloak cannot be signed in to or read" sign-in

# failed_write <case name> <owner set: yes|no> <failing step> <what failed> <what was written> <that case in words>: the
# task fails and names that step and exactly what it wrote or may have written.
failed_write() {
  run_owner "$1" service-account-someone "$2" "$3"
  [ "$status" != 0 ] || { show_output; fail "$6 exited 0"; }
  grep -qxF "keycloak:agent-owner: $4; written or possibly written: $5; run again to complete it" "$output_file" ||
    { show_output; fail "$6 does not name the step and exactly: $5"; }
  echo "$6 names exactly $5"
}
owner_write="agent_owner of agent-mozart" group_write="the group /agent-callers/person-id"
failed_write owner-write no owner "agent-mozart's agent_owner could not be written" "$owner_write" "a failed owner write"
[ ! -e "$FAKE_STATE/group-created" ] || fail "a failed owner write went on to create the callers group"
failed_write group-create no create "/agent-callers/person-id could not be created" "$owner_write, $group_write" \
  "a failed group creation"
[ -e "$FAKE_STATE/owner-written" ] || { show_output; fail "a person named like a service account was not taken as owner"; }
failed_write owner-already-set yes create "/agent-callers/person-id could not be created" "$group_write" \
  "a failed group creation with the owner already set"
[ ! -e "$FAKE_STATE/owner-written" ] || fail "an owner that was already set was written again"
failed_write read-back no read-back "/agent-callers/person-id did not read back" "$owner_write, $group_write" \
  "a group that does not read back"

export FAKE_ACCOUNT='{"id": "agent-account-id", "username": "service-account-agent-mozart", "email": "mozart@example.invalid",
  "firstName": "Wolfgang", "lastName": "Mozart", "enabled": true, "requiredActions": [],
  "attributes": {"locale": ["de"]}}'
run_owner created service-account-someone no
[ "$status" = 0 ] || { show_output; fail "the run with nothing failing did not exit 0"; }
[ "$(cat "$FAKE_STATE/group-created")" = '{"name": "person-id"}' ] ||
  { show_output; fail "the group is not created under the person's id from stdin"; }
grep -qF "service-account-someone's callers group is /agent-callers/person-id" "$output_file" ||
  { show_output; fail "the callers group is not printed beside the username"; }
echo "with nothing failing the group is created from stdin and printed beside the username"
[ "$(yq -p json -o json -I0 'sort_keys(..)' "$FAKE_STATE/owner-written")" = \
  "$(yq -p json -o json -I0 'sort_keys(..)' <<<'{"username": "service-account-agent-mozart",
    "email": "mozart@example.invalid", "firstName": "Wolfgang", "lastName": "Mozart",
    "attributes": {"locale": ["de"], "agent_owner": ["person-id"]}}')" ] ||
  { sed 's/^/  /' "$FAKE_STATE/owner-written" >&2; fail "the owner write does not send the five profile fields alone"; }
echo "the owner write sends the five profile fields as read with agent_owner set, and no enabled"
unset FAKE_ACCOUNT

export FAKE_OWNER_SET=no
for signal in INT TERM HUP; do
  interrupted_run "$signal" read "nothing changed" agent-mozart service-account-someone
  [ ! -e "$FAKE_STATE/group-created" ] || fail "SIG$signal before the first write went on to create the callers group"
  [ ! -e "$FAKE_STATE/owner-written" ] || fail "SIG$signal before the first write went on to write agent_owner"
  interrupted_run "$signal" owner "written or possibly written: agent_owner of agent-mozart; run again to complete it" \
    agent-mozart service-account-someone
  [ ! -e "$FAKE_STATE/group-created" ] || fail "SIG$signal during the owner write went on to create the callers group"
  echo "SIG$signal to mise run alone names what was written, or before the first write that nothing changed"
done

for signal in HUP TERM; do
  read_back_run "$signal" agent-mozart service-account-someone
  [ -e "$FAKE_STATE/group-created" ] || fail "SIG$signal after the read back came before the last write"
  echo "SIG$signal after the read back says that everything is written and ends with ${signal_status[$signal]}"
done
