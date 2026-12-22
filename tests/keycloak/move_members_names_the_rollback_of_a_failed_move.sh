#!/usr/bin/env bash
# Drive `mise run keycloak:move-members --delete-old` against a fake kubectl whose kcadm answers from a small model of
# two groups, for the outcomes the cluster cannot arrange: a join that fails and a join that reports success and does
# not take leave the old group in place and name the rollback, a failed dump deletes its file and moves nothing, and no
# secret stands in an argument. A join that takes deletes the old group, so the cases that keep it can tell.
# Usage: mise exec -- tests/keycloak/move_members_names_the_rollback_of_a_failed_move.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_kcadm.sh
source "$repository_root/tests/keycloak/fake_kcadm.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT

# FAKE_JOIN is takes, fails or is-ignored (reported as done, nobody joins); FAKE_DUMP is works or fails.
cat >"$work_directory/answers" <<'ANSWERS'
answer() {
  case " $* " in
    *" pg_dump "*)
      echo "a partial or whole dump"
      [ "$FAKE_DUMP" = works ] || { echo "pg_dump: error: a row of the realm" >&2; exit 1; }
      return 0 ;;
    *" pg_restore --list "*) cat >/dev/null; return 0 ;;
  esac
  case "$kcadm_arguments" in
    "get group-by-path/old-group "*) echo old-id,/old-group ;;
    "get group-by-path/new-group "*) echo new-id,/new-group ;;
    "get groups/old-id/children "*) ;;
    "get groups/old-id/members "*"--offset 0 "*) echo member-id ;;
    "get groups/new-id/members "*"--offset 0 "*) [ ! -e "$FAKE_STATE/joined" ] || echo member-id ;;
    "get groups/"*"-id/members "*) ;;
    "get users/member-id/groups "*) echo old-id ;;
    "update users/member-id/groups/new-id "*)
      case "$FAKE_JOIN" in
        takes) touch "$FAKE_STATE/joined" ;;
        fails) exit 1 ;;
        is-ignored) ;;
      esac ;;
    "delete groups/old-id "*) touch "$FAKE_STATE/old-group-deleted" ;;
    *) return 1 ;;
  esac
}
ANSWERS
export FAKE_ANSWERS="$work_directory/answers"
install_fake_kcadm "$work_directory/bin"

show_output() { sed 's/^/  /' "$output_file" >&2; }
# run_task <case name> <join: takes|fails|is-ignored> <dump: works|fails>: moves /old-group to /new-group with
# --delete-old; sets status, output_file, dump_file and FAKE_STATE.
run_task() {
  export FAKE_STATE="$work_directory/state-$1" FAKE_JOIN="$2" FAKE_DUMP="$3"
  mkdir "$FAKE_STATE"
  output_file="$work_directory/output-$1" dump_file="$work_directory/dump-$1"
  status=0
  (cd "$repository_root" && mise run keycloak:move-members /old-group /new-group "$dump_file" --delete-old) \
    >"$output_file" 2>&1 || status=$?
  [ -e "$FAKE_STATE/signed-in" ] || { show_output; fail "$1: the task never signed in"; }
  [ -e "$FAKE_STATE/config-removed" ] || { show_output; fail "$1: the sign-in file was not removed"; }
}
# rolled_back <what failed>: the run failed, kept the old group and named the rollback with its own dump.
rolled_back() {
  [ "$status" != 0 ] || { show_output; fail "$1 exited 0"; }
  [ ! -e "$FAKE_STATE/old-group-deleted" ] || { show_output; fail "$1 deleted the old group"; }
  grep -qF "mise run db:load-dump keycloak $dump_file rolls back" "$output_file" ||
    { show_output; fail "$1 does not name the rollback"; }
  [ -s "$dump_file" ] || { show_output; fail "$1 left no dump to roll back to"; }
}

run_task takes takes works
[ "$status" = 0 ] && [ -e "$FAKE_STATE/old-group-deleted" ] ||
  { show_output; fail "a join that takes did not end with the old group deleted"; }
grep -qF "old group: 1 members; new group: 1 members, every one of the old group among them" "$output_file" ||
  { show_output; fail "the move does not print the counts"; }
if grep -qF member-id "$output_file"; then show_output; fail "the move prints a member's id"; fi
echo "a join that takes prints the counts, no member, and deletes the old group"

run_task join-fails fails works
rolled_back "a join that fails"
grep -qF "could not join /new-group" "$output_file" || { show_output; fail "the failed join is not named"; }
echo "a join that fails leaves the old group and names the rollback"

run_task join-ignored is-ignored works
rolled_back "a join that does not take"
grep -qF "not every member of /old-group is in /new-group" "$output_file" ||
  { show_output; fail "the check after the join is not named"; }
echo "a join that reports success and does not take leaves the old group and names the rollback"

run_task dump-fails takes fails
[ "$status" != 0 ] || { show_output; fail "a failed dump exited 0"; }
[ ! -e "$dump_file" ] || { show_output; fail "a failed dump left its file"; }
[ ! -e "$FAKE_STATE/joined" ] && [ ! -e "$FAKE_STATE/old-group-deleted" ] ||
  { show_output; fail "a failed dump moved or deleted something"; }
grep -qF "nothing moved" "$output_file" || { show_output; fail "a failed dump does not say that nothing moved"; }
if grep -qF "a row of the realm" "$output_file"; then show_output; fail "pg_dump's message is printed"; fi
echo "a failed dump deletes its file, moves nothing and keeps pg_dump's message in its log"
