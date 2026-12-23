#!/usr/bin/env bash
# Drive `mise run litellm:admin` against a fake kubectl, kcadm and curl, for the outcomes a cluster cannot arrange: a
# missing argument is refused before any call; a run on nothing writes the budget, the membership and the customer row
# in that order, and a second run sends no write and prints unchanged; a failure and a lost answer at each of the five
# writes, and a failed read-back after each of three, name what was written or may have been and never claim that
# nothing changed, a customer row that cannot be read before the first write stops the run with nothing written, and running again completes the work without resetting a customer's spend; HUP, INT and TERM after an
# attempted write, during the membership write included, name the writes, exit with the signal's status and leave no
# sign-in file, scratch directory or process, as a closed terminal does; and no output holds the person's id, the fingerprint, a key or a reply
# body.
# Usage: mise exec -- tests/litellm/admin_names_what_a_failed_write_may_have_left.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_litellm.sh
source "$repository_root/tests/litellm/fake_litellm.sh"
# shellcheck source=own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
master_key=sk-fake-master-key-0001
reply_body=REPLY-BODY-THAT-MUST-NOT-APPEAR
person_id=11111111-2222-3333-4444-555555555555
issuer=https://fake.example/realms/hallucinai

# The cell adds to the shared fakes (tests/litellm/fake_litellm.sh) what it alone answers: Keycloak's users, the admin
# group and the person's membership, which the fake kcadm keeps in FAKE_STATE/member and records as the write "membership".
# FAKE_FAILING_WRITE=membership fails that write, applied and lost with FAKE_TRANSPORT_FAILURE, and FAKE_READBACK_FAILS=membership
# fails the read of the groups once it was written.
cat >"$work_directory/answers" <<'FAKE'
# With FAKE_TERM_AT_REMOVAL a TERM reaches the run's process group while the sign-in file is removed.
at_removal() { [ -z "${FAKE_TERM_AT_REMOVAL-}" ] || go_tool_terms "$(cat "$FAKE_STATE/run")"; }
answer() {
  case "$kcadm_arguments" in
    "get users --target-realm "*"--query search=\"alice\""*)
      if [[ "$kcadm_arguments" == *"--offset 0 "* ]]; then echo "[{\"id\": \"$FAKE_PERSON_ID\", \"username\": \"alice\"}]"; else echo '[]'; fi ;;
    "get users --target-realm "*) echo '[]' ;;
    "get group-by-path/services/litellm/admin "*) echo admin-group-id ;;
    "get users/$FAKE_PERSON_ID/groups --target-realm "*)
      if [ "${FAKE_READBACK_FAILS-}" = membership ] && [ -f "$FAKE_STATE/member" ]; then exit 1; fi
      if [ -f "$FAKE_STATE/member" ]; then
        case "$kcadm_arguments" in *"--fields path"*) echo /services/litellm/admin ;; *) echo admin-group-id ;; esac
      fi ;;
    "update users/$FAKE_PERSON_ID/groups/admin-group-id "*)
      echo "membership" >>"$FAKE_STATE/writes"
      [ "${FAKE_SIGNAL_AT-}" != membership ] || interrupt_run "$FAKE_SIGNAL"
      if [ "${FAKE_FAILING_WRITE-}" = membership ]; then
        echo "Resource not found for url: http://localhost:8080/admin/realms/hallucinai/users/$FAKE_PERSON_ID/groups/admin-group-id" >&2
        [ -z "${FAKE_TRANSPORT_FAILURE-}" ] || touch "$FAKE_STATE/member"
        exit 1
      fi
      touch "$FAKE_STATE/member" ;;
    *) return 1 ;;
  esac
}
FAKE
: >"$work_directory/routes"
declare -f go_tool_terms >>"$work_directory/answers"
export FAKE_MASTER_KEY="$master_key" FAKE_REPLY_BODY="$reply_body" FAKE_PERSON_ID="$person_id" FAKE_ISSUER="$issuer" \
  FAKE_ANSWERS="$work_directory/answers" FAKE_ROUTES="$work_directory/routes"
install_fake_litellm "$fake_bin"

# The fingerprint is agent-runtime's recipe, computed here apart from the command.
fingerprint="$(ISS="$issuer" SUB="$person_id" python3 -I -c '
import hashlib, json, os
identity = json.dumps([os.environ["ISS"], os.environ["SUB"]], ensure_ascii=False, separators=(",", ":"))
print("fp-" + hashlib.sha256(identity.encode("utf-8")).hexdigest())')"

# seed <case name> <none|finite-budget|customer>: a fresh fake LiteLLM and Keycloak. finite-budget is an admin budget
# with a limit, a customer on the person budget with spend 3 and an alias, and nothing else.
seed() {
  fresh_fake_state "$1"
  case "$2" in
    finite-budget) put_budget litellm-admin 5 1d ;;
    customer)
      put_budget litellm-admin null 1mo
      printf '{"user_id":"%s","spend":3,"alias":"keep","budget_id":"person-monthly"}\n' "$fingerprint" >"$FAKE_STATE/customers/$fingerprint.json" ;;
  esac
}
# scan_for_secrets <what> <output>: fails when the output holds the person's id, the fingerprint, a key or a reply body.
scan_for_secrets() {
  local secret
  for secret in "$master_key" "$reply_body" "$person_id" "$fingerprint"; do
    case "$2" in *"$secret"*) fail "the output of $1 holds a key, a reply body, an id or the fingerprint" ;; esac
  done
}
# run_task <expected exit> <task argument>...: runs the task in FAKE_STATE, which must end as expected, and sets status,
# output, writes and written_paths. No output holds the person's id, the fingerprint, a key or a reply body.
run_task() {
  local expected="$1"
  shift
  status=0
  : >"$FAKE_STATE/writes"
  output="$(cd "$repository_root" && mise run "$@" 2>&1)" || status=$?
  writes="$(cat "$FAKE_STATE/writes")"
  written_paths="$(cut -d ' ' -f 1 <<<"$writes")"
  scan_for_secrets "$*" "$output"
  [ "$status" = "$expected" ] || fail "$*: exit $status, not $expected: $output"
}
customer_field() { field "$FAKE_STATE/customers/$fingerprint.json" "$1"; }
# completes <case name>: a run without failure ends the work: the budget, the membership and the customer row on it.
completes() {
  unset FAKE_FAILING_WRITE FAKE_TRANSPORT_FAILURE FAKE_READBACK_FAILS FAKE_PREWRITE_FAILS
  run_task 0 litellm:admin alice
  [ -f "$FAKE_STATE/member" ] || fail "$1: the rerun left the person out of the group"
  [ "$(budget_field litellm-admin '.max_budget // "null"')" = null ] && [ "$(budget_field litellm-admin .budget_duration)" = 1mo ] ||
    fail "$1: the rerun left the admin budget limited"
  [ "$(customer_field .budget_id)" = litellm-admin ] || fail "$1: the rerun left the customer off the admin budget"
}

seed missing-argument none
run_task 1 litellm:admin
grep -q 'nothing changed$' <<<"$output" || fail "missing-argument: not refused with nothing changed: $output"
[ ! -s "$FAKE_STATE/calls" ] || fail "missing-argument: a call was made: $(cat "$FAKE_STATE/calls")"
echo "a missing argument is refused with nothing changed and no call"

seed fresh none
run_task 0 litellm:admin alice
[ "$written_paths" = $'/budget/new\nmembership\n/customer/new' ] || fail "fresh: the writes are not budget, membership, customer: $writes"
grep -q '^litellm:admin: alice is in ' <<<"$output" && ! grep -qE 'possibly|run again|nothing changed' <<<"$output" ||
  fail "fresh: a finished run does not say it finished: $output"
[ "$(customer_field .user_id)" = "$fingerprint" ] || fail "fresh: the row is not under agent-runtime's fingerprint"
run_task 0 litellm:admin alice
[ -z "$writes" ] || fail "second run: a write was sent: $writes"
grep -q '^litellm:admin: alice unchanged$' <<<"$output" || fail "second run: no unchanged line: $output"
echo "a run on nothing writes the budget, the membership and the customer row, in that order, and a second sends no write and prints unchanged"

# A customer row that cannot be read before the first write stops the run with nothing written.
seed unreadable-customer none
export FAKE_PREWRITE_FAILS=customer
run_task 1 litellm:admin alice
[ -z "$writes" ] || fail "unreadable customer: a write was sent before the customer was read: $writes"
grep -q 'nothing changed$' <<<"$output" || fail "unreadable customer: not refused with nothing changed: $output"
unset FAKE_PREWRITE_FAILS
echo "a customer row that cannot be read before the first write ends the run with nothing written and nothing changed"

# A failure and a lost answer at each write, each followed by a run that completes the work.
write_cases=(
  'none:/budget/new:budget litellm-admin'
  'finite-budget:/budget/update:budget litellm-admin'
  'none:membership:alice in /services/litellm/admin'
  'none:/customer/new:customer row of alice'
  'customer:/customer/update:customer row of alice'
)
for write_case in "${write_cases[@]}"; do
  IFS=: read -r scenario failing named <<<"$write_case"
  for lost in "" 1; do
    seed "fail-${failing//\//-}-$lost" "$scenario"
    export FAKE_FAILING_WRITE="$failing" FAKE_TRANSPORT_FAILURE="$lost"
    run_task 1 litellm:admin alice
    grep -qF "written or possibly written: " <<<"$output" && grep -qF "$named" <<<"$output" && grep -q 'run again to complete it$' <<<"$output" ||
      fail "$failing lost=$lost: the output does not name the write and the rerun: $output"
    ! grep -q 'nothing changed' <<<"$output" || fail "$failing lost=$lost: a run that wrote claims nothing changed: $output"
    [ "$(tail -n 1 <<<"$written_paths")" = "$failing" ] || fail "$failing lost=$lost: a write ran after the failed one: $writes"
    completes "$failing lost=$lost"
    [ "$scenario" != customer ] || {
      [ "$(customer_field .spend)" = 3 ] && [ "$(customer_field .alias)" = keep ] ||
        fail "$failing lost=$lost: the rerun changed the customer's spend or alias"
    }
  done
done
unset FAKE_FAILING_WRITE FAKE_TRANSPORT_FAILURE
echo "a failure and a lost answer at each of the five writes name what may be written, never claim nothing changed, and a rerun completes it with the spend kept"

# A read-back that fails after its own write names that write; the write before it was sent and the next one was not.
readback_cases=(
  'budget:/budget/new:budget litellm-admin'
  'membership:membership:alice in /services/litellm/admin'
  'customer:/customer/new:customer row of alice'
)
for readback_case in "${readback_cases[@]}"; do
  IFS=: read -r readback last_write named <<<"$readback_case"
  seed "readback-$readback" none
  export FAKE_READBACK_FAILS="$readback"
  run_task 1 litellm:admin alice
  grep -qF "written or possibly written: " <<<"$output" && grep -qF "$named" <<<"$output" && ! grep -q 'nothing changed' <<<"$output" ||
    fail "readback $readback: the output does not name what was written: $output"
  [ "$(tail -n 1 <<<"$written_paths")" = "$last_write" ] || fail "readback $readback: the last write is not '$last_write': $writes"
  completes "readback $readback"
done
unset FAKE_READBACK_FAILS
echo "a failed read-back after the budget, the membership or the customer row names what was written, and a rerun completes it"

# signal_run <case name> [<file of FAKE_STATE>]: starts the task on nothing in a session of its own, with its budget
# write held, and returns once the file, by default writes, holds something; sets run_pid.
run_pid=""
signal_run() {
  seed "$1" none
  mkdir "$FAKE_STATE/scratch"
  (cd "$repository_root" && FAKE_SLOW_WRITE=/budget/new TMPDIR="$FAKE_STATE/scratch" \
    exec "${in_own_session[@]}" mise run litellm:admin alice) >"$work_directory/signal-output" 2>&1 &
  run_pid=$!
  echo "$run_pid" >"$FAKE_STATE/run"
  wait_for_file "$FAKE_STATE/${2-writes}" "$run_pid" ||
    fail "$1: the run never filled ${2-writes}: $(cat "$work_directory/signal-output")"
}
# left_nothing <case name>: the sign-in file and the scratch directory are gone.
left_nothing() {
  [ -e "$FAKE_STATE/config-removed" ] && [ -z "$(ls -A "$FAKE_STATE/scratch")" ] ||
    fail "$1: the sign-in file or the scratch directory was left: $(ls -A "$FAKE_STATE/scratch")"
}
# A signal after an attempted write names it and ends with the signal's status. A signal to mise run alone reaches the
# task while its write is still unanswered.
for signal_end in "${signal_ends[@]}"; do
  IFS=: read -r reach signal_name _ <<<"$signal_end"
  signal_run "$signal_end"
  if [ "$reach" = run ]; then
    interrupt_run "$signal_name"
    touch "$FAKE_STATE/release"
  else
    end_by_signal "$signal_end" "$run_pid"
  fi
  wait_for_session "$run_pid" || fail "$signal_end: the run did not end: $(cat "$work_directory/signal-output")"
  status=0
  wait "$run_pid" || status=$?
  [ "$status" = "${signal_status[$signal_name]}" ] ||
    fail "$signal_end: mise run ended $status, not ${signal_status[$signal_name]}: $(cat "$work_directory/signal-output")"
  grep -qF 'litellm:admin: interrupted; written or possibly written: budget litellm-admin; run again to complete it' \
    "$work_directory/signal-output" ||
    fail "$signal_end: the output does not name the write: $(cat "$work_directory/signal-output")"
  left_nothing "$signal_end"
  scan_for_secrets "$signal_end" "$(cat "$work_directory/signal-output")"
  completes "$signal_end"
done
echo "HUP, INT and TERM after an attempted write name it, leave no sign-in file or scratch directory and a rerun completes it"

# A second TERM to the group while the sign-in file is removed, which kubectl, a Go program, would take, does not stop the
# removal.
FAKE_TERM_AT_REMOVAL=yes signal_run term-at-removal
kill -TERM -- "-$run_pid"
wait_for_session "$run_pid" || fail "term-at-removal: the run did not end: $(cat "$work_directory/signal-output")"
wait "$run_pid" || true
left_nothing term-at-removal
completes term-at-removal
echo "a TERM to the group while the sign-in file is removed leaves no sign-in file"

# A signal while a forward is still starting, here Keycloak's, before kubectl says that it listens, ends it with the task.
FAKE_SILENT_FORWARD=yes signal_run starting-forward silent-forward
kill -TERM -- "-$run_pid"
wait_for_session "$run_pid" ||
  fail "starting-forward: a process of the task, the starting forward among them, outlived the signal: $(cat "$work_directory/signal-output")"
status=0
wait "$run_pid" || status=$?
[ "$status" = 143 ] || fail "starting-forward: mise run ended $status, not 143: $(cat "$work_directory/signal-output")"
left_nothing starting-forward
echo "a TERM while a forward is still starting leaves no forward, sign-in file or scratch directory"

# While kcadm writes the membership, its redirections hold the command's stderr, where the names must not go.
for signal_name in INT TERM HUP; do
  name="membership-signal-$signal_name"
  seed "$name" none
  mkdir "$FAKE_STATE/scratch"
  status=0
  FAKE_SIGNAL="$signal_name" FAKE_SIGNAL_AT=membership TMPDIR="$FAKE_STATE/scratch" \
    run_in_terminal "$work_directory/signal-output" litellm:admin alice || status=$?
  [ "$status" = "${signal_status[$signal_name]}" ] ||
    fail "$name: mise run ended $status, not ${signal_status[$signal_name]}: $(cat "$work_directory/signal-output")"
  grep -qF 'litellm:admin: interrupted; written or possibly written: budget litellm-admin, alice in /services/litellm/admin; run again to complete it' \
    "$work_directory/signal-output" ||
    fail "$name: the output does not name the writes: $(cat "$work_directory/signal-output")"
  ! grep -q '^/customer/' "$FAKE_STATE/writes" || fail "$name: the run went on to the customer row"
  left_nothing "$name"
  scan_for_secrets "$name" "$(cat "$work_directory/signal-output")"
  completes "$name"
done
echo "HUP, INT and TERM during the membership write name the budget and the membership"

# A closed terminal leaves nothing to say the writes to; what the task made still goes.
seed closed-terminal none
mkdir "$FAKE_STATE/scratch"
status=0
(cd "$repository_root" && FAKE_SLOW_WRITE=/budget/new TMPDIR="$FAKE_STATE/scratch" \
  in_terminal close "$FAKE_STATE/writes" "$work_directory/signal-output" mise run litellm:admin alice) || status=$?
[ "$status" = 129 ] || fail "closed-terminal: mise run ended $status, not 129: $(cat "$work_directory/signal-output")"
left_nothing closed-terminal
completes closed-terminal
echo "a closed terminal after an attempted write leaves no sign-in file or scratch directory, and a rerun completes the work"
