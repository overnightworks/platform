#!/usr/bin/env bash
# Drive `mise run keycloak:agent-owner` against a fake kubectl whose kcadm answers from fixed data, for the outcomes the
# cluster cannot arrange: a name no person carries, a service account's name (in any case) and a name that only
# another user's email carries are refused with nothing changed, a person whose username starts like a service
# account's is taken, the secret stands in no argument, a membership write or a callers group's creation that fails, or a
# later read back, names what was written and does not claim that nothing changed, a missing /agent-callers is refused
# with nothing changed, a refused sign-in is named with nothing changed, a line its caller wrote to the same file before
# the task survives, and a signal to the mise run alone names what was written, or before the first write that nothing
# changed, and one after the read back says that everything is written; each ends the run with the signal's status.
# Usage: mise exec -- tests/keycloak/agent_owner_names_what_a_failed_write_left.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_kcadm.sh
source "$repository_root/tests/keycloak/fake_kcadm.sh"
# shellcheck source=../litellm/own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
work_directory="$(mktemp -d)"
run_pid=""
# A failed case may leave the last run's session behind.
trap '[ -z "$run_pid" ] || end_session "$run_pid"; rm -rf "$work_directory"' EXIT

# The answers are what the task asks kcadm. Its user search behaves like Keycloak's: a quoted value matches a username
# or an email exactly, case-insensitively, and a service account never answers. FAKE_OWNER_SET is "yes" when the
# agent's account already names the person; FAKE_FAILS is the step that fails: sign-in (every call is refused), parent,
# join, create or read-back.
# FAKE_SIGNAL_AT is the call during which the mise run alone gets FAKE_SIGNAL: read, before the first write, or join,
# after the owner's.
cat >"$work_directory/answers" <<'ANSWERS'
answer() {
  if [ "$FAKE_FAILS" = sign-in ]; then echo "Invalid client or Invalid client credentials [unauthorized_client]" >&2; exit 1; fi
  case "$kcadm_arguments" in
    "get clients --target-realm "*"--query clientId="*)
      [ "${FAKE_SIGNAL_AT:-}" != read ] || interrupt_run "$FAKE_SIGNAL"
      echo agent-client-id ;;
    "get clients/agent-client-id/service-account-user "*) echo agent-account-id ;;
    "get users --target-realm "*"--query search="*)
      searched="$(sed -n 's/.*--query search="\([^"]*\)".*/\1/p' <<<"$kcadm_arguments")"
      searched="${searched,,}"
      found=()
      if [[ "$kcadm_arguments" == *"--offset 0 "* ]]; then
        while IFS='|' read -r id username is_service_account email; do
          [ "$is_service_account" = no ] || continue
          if [ "$username" = "$searched" ] || [ "$email" = "$searched" ]; then found+=("{\"id\": \"$id\", \"username\": \"$username\"}"); fi
        done <<'USERS'
person-id|service-account-someone|no|
agent-account-id|service-account-agent-mozart|yes|
other-person-id|other|no|ghost
USERS
      fi
      echo "[$(IFS=,; echo "${found[*]}")]" ;;
    "get users/agent-account-id "*)
      if [ "$FAKE_OWNER_SET" = yes ] || [ -e "$FAKE_STATE/owner-written" ]; then
        echo '{"id": "agent-account-id", "attributes": {"agent_owner": ["person-id"]}}'
      else echo '{"id": "agent-account-id", "attributes": {}}'; fi ;;
    "update users/agent-account-id "*) cat >"$FAKE_STATE/owner-written" ;;
    "get group-by-path/agent-owners "*) echo owners-group-id,/agent-owners ;;
    "get users/person-id/groups "*"--fields id "*) ;;
    "get users/person-id/groups "*"--fields path "*) [ "$FAKE_FAILS" = read-back ] || echo /agent-owners ;;
    "update users/person-id/groups/owners-group-id "*)
      [ "${FAKE_SIGNAL_AT:-}" != join ] || interrupt_run "$FAKE_SIGNAL"
      [ "$FAKE_FAILS" != join ] || exit 1 ;;
    "get group-by-path/agent-callers "*) [ "$FAKE_FAILS" != parent ] || exit 1; echo callers-id,/agent-callers ;;
    "get groups/callers-id/children "*"--offset 0 "*) [ ! -e "$FAKE_STATE/group-created" ] || echo person-id ;;
    "get groups/callers-id/children "*) ;;
    "create groups/callers-id/children "*)
      [ "$FAKE_FAILS" != create ] || exit 1
      cat >"$FAKE_STATE/group-created" ;;
    *) return 1 ;;
  esac
}
ANSWERS
export FAKE_ANSWERS="$work_directory/answers"
install_fake_kcadm "$work_directory/bin"

# run_task <case name> <username> <owner set: yes|no> [<failing step>]: runs the task and sets status, output_file and
# FAKE_STATE.
run_task() {
  export FAKE_STATE="$work_directory/state-$1" FAKE_OWNER_SET="$3" FAKE_FAILS="${4:-}"
  mkdir "$FAKE_STATE"
  output_file="$work_directory/output-$1"
  status=0
  { echo "line before the task"; (cd "$repository_root" && mise run keycloak:agent-owner agent-mozart "$2") || status=$?; } \
    >"$output_file" 2>&1
  [ "$(head -n 1 "$output_file")" = "line before the task" ] ||
    { show_output; fail "$1: the task overwrote what its caller had written to the same file"; }
}
show_output() { sed 's/^/  /' "$output_file" >&2; }

# refused_unchanged <case name> <username> <what it is> [<reason> <failing step>]: the task refuses before any write
# with that reason, without one as no person.
refused_unchanged() {
  local reason="${4:-no person named }"
  run_task "$1" "$2" no "${5:-}"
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

run_task person service-account-someone no join
[ "$status" != 0 ] || { show_output; fail "a failing membership write exited 0"; }
[ -e "$FAKE_STATE/owner-written" ] || { show_output; fail "a person named like a service account was not taken as owner"; }
if grep --quiet 'nothing changed' "$output_file"; then show_output; fail "a failure after the owner write claims nothing changed"; fi
grep --quiet 'agent_owner of agent-mozart.*run again to complete it' "$output_file" || { show_output; fail "the failure names no written agent_owner and no way back"; }
echo "a failure after the owner write names what was written and that running again completes it"

run_task owner-already-set service-account-someone yes join
[ "$status" != 0 ] || { show_output; fail "a failing membership write exited 0 with the owner set"; }
[ ! -e "$FAKE_STATE/owner-written" ] || fail "an owner that was already set was written again"
if grep --quiet 'nothing changed' "$output_file"; then show_output; fail "a failed membership write claims nothing changed"; fi
grep --quiet 'written or possibly written: service-account-someone in /agent-owners; run again to complete it' "$output_file" ||
  { show_output; fail "the failed membership write is not named"; }
echo "a failed membership write with the owner already set names the membership and that running again completes it"

written='written or possibly written: agent_owner of agent-mozart, service-account-someone in /agent-owners, the group /agent-callers/person-id; run again to complete it'
run_task group-create service-account-someone no create
[ "$status" != 0 ] || { show_output; fail "a failing group creation exited 0"; }
grep -qF "/agent-callers/person-id could not be created; $written" "$output_file" ||
  { show_output; fail "the failed group creation does not name what was written"; }
echo "a failed group creation names the owner, the membership and the group"

run_task read-back service-account-someone no read-back
[ "$status" != 0 ] || { show_output; fail "a failing read back exited 0"; }
grep -qF "did not read back in /agent-owners; $written" "$output_file" ||
  { show_output; fail "a failure after the group creation does not name the group"; }
echo "a failure after the group creation names the group among what was written"

run_task created service-account-someone no
[ "$status" = 0 ] || { show_output; fail "the run with nothing failing did not exit 0"; }
[ "$(cat "$FAKE_STATE/group-created")" = '{"name": "person-id"}' ] ||
  { show_output; fail "the group is not created under the person's id from stdin"; }
grep -qF "service-account-someone's callers group is /agent-callers/person-id" "$output_file" ||
  { show_output; fail "the callers group is not printed beside the username"; }
echo "with nothing failing the group is created from stdin and printed beside the username"

# one_line <what failed>: the task says one line only.
one_line() {
  [ "$(grep -cF 'keycloak:agent-owner: ' "$output_file")" = 1 ] ||
    { show_output; fail "$1 makes the task say more or less than one line"; }
}

# interrupted_run <signal> <call, as FAKE_SIGNAL_AT> <line it ends on>: the task, signalled during that call, ends
# non-zero with that line and creates no callers group.
interrupted_run() {
  export FAKE_STATE="$work_directory/state-$1-$2" FAKE_OWNER_SET=no FAKE_FAILS="" FAKE_SIGNAL="$1" FAKE_SIGNAL_AT="$2"
  mkdir "$FAKE_STATE"
  output_file="$work_directory/output-$1-$2"
  status=0
  run_in_terminal "$output_file" keycloak:agent-owner agent-mozart service-account-someone || status=$?
  [ "$status" = "${signal_status[$1]}" ] ||
    { show_output; fail "SIG$1 during the $2 ended $status, not ${signal_status[$1]}"; }
  grep -qF "keycloak:agent-owner: interrupted; $3" "$output_file" ||
    { show_output; fail "SIG$1 during the $2 does not end on 'interrupted; $3'"; }
  one_line "SIG$1 during the $2"
  [ ! -e "$FAKE_STATE/group-created" ] || fail "SIG$1 during the $2 went on to create the callers group"
}
for signal in INT TERM HUP; do
  interrupted_run "$signal" read "nothing changed"
  [ ! -e "$FAKE_STATE/owner-written" ] || fail "SIG$signal before the first write went on to write agent_owner"
  interrupted_run "$signal" join \
    "written or possibly written: agent_owner of agent-mozart, service-account-someone in /agent-owners; run again to complete it"
  echo "SIG$signal to mise run alone names what was written, or before the first write that nothing changed"
done

# read_back_run <signal>: the task's output is a pipe filled to its capacity, so its last line stands still after the
# read back, where the signal to its process group meets it.
read_back_run() {
  local pipe task deadline=$((SECONDS + 60))
  export FAKE_STATE="$work_directory/state-read-back-$1" FAKE_OWNER_SET=no FAKE_FAILS="" FAKE_SIGNAL_AT=""
  mkdir "$FAKE_STATE"
  output_file="$work_directory/output-read-back-$1"
  mkfifo "$FAKE_STATE/output-pipe"
  exec {full}<>"$FAKE_STATE/output-pipe"
  python3 -I -c '
import os, sys
pipe = os.open(sys.argv[1], os.O_WRONLY | os.O_NONBLOCK)
for block in (b"x" * 4096, b"x"):
    try:
        while True:
            os.write(pipe, block)
    except BlockingIOError:
        pass' "$FAKE_STATE/output-pipe"
  (cd "$repository_root" && exec "${in_own_session[@]}" mise run keycloak:agent-owner agent-mozart service-account-someone) \
    >&"$full" 2>"$output_file" &
  run_pid=$!
  until task="$(pgrep -P "$run_pid")" && grep -qs pipe_write "/proc/$task/wchan"; do
    kill -0 "$run_pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ] ||
      { show_output; fail "SIG$1 after the read back: the task never stood at its last line"; }
    sleep 0.02
  done
  kill "-$1" -- "-$run_pid"
  wait_for_session "$run_pid" || { show_output; fail "SIG$1 after the read back did not end the task"; }
  status=0
  wait "$run_pid" || status=$?
  run_pid=""
  exec {full}>&-
  [ "$status" = "${signal_status[$1]}" ] ||
    { show_output; fail "SIG$1 after the read back ended $status, not ${signal_status[$1]}"; }
  grep -qF "keycloak:agent-owner: interrupted; everything is written and read back" "$output_file" ||
    { show_output; fail "SIG$1 after the read back does not say that everything is written"; }
  one_line "SIG$1 after the read back"
  [ -e "$FAKE_STATE/group-created" ] || fail "SIG$1 after the read back came before the last write"
}
for signal in HUP TERM; do
  read_back_run "$signal"
  echo "SIG$signal after the read back says that everything is written and ends with ${signal_status[$signal]}"
done
