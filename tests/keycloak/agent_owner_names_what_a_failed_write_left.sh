#!/usr/bin/env bash
# Drive `mise run keycloak:agent-owner` against a fake kubectl whose kcadm answers from fixed data, for the outcomes the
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
# owner, create or read-back.
# FAKE_SIGNAL_AT is the call during which the mise run alone gets FAKE_SIGNAL: read, before the first write, or owner,
# the first write.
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

# failed_write <case name> <owner set: yes|no> <failing step> <what failed> <what was written> <that case in words>: the
# task fails and names that step and exactly what it wrote or may have written.
failed_write() {
  run_task "$1" service-account-someone "$2" "$3"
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
  interrupted_run "$signal" owner "written or possibly written: agent_owner of agent-mozart; run again to complete it"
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
