#!/usr/bin/env bash
# Drive `mise run keycloak:move-members --delete-old` against a fake kubectl whose kcadm answers from a small model of
# two groups, for the outcomes the cluster cannot arrange: a join that fails, a join that reports success and does not
# take and a signal to the mise run alone after a join leave the old group in place and name the rollback, a failed dump,
# one pg_restore cannot list or one during which the run is signalled deletes its file and moves nothing, the rollback line
# quotes a path for the shell, and no secret
# stands in an argument. A join that takes deletes the old group, so the cases that keep it can tell. It also proves that
# a relative <file> is the caller's and named absolute, and that a file inside the checkout and a path without a leading
# slash are refused before anything is written.
# Usage: mise exec -- tests/keycloak/move_members_names_the_rollback_of_a_failed_move.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_kcadm.sh
source "$repository_root/tests/keycloak/fake_kcadm.sh"
work_directory="$(realpath "$(mktemp -d)")"
trap 'rm -rf "$work_directory"' EXIT

# FAKE_JOIN is takes, fails, is-ignored (reported as done, nobody joins) or signal-<name> (joins, then sends the mise
# run alone that signal); FAKE_DUMP is works, fails, unlisted (pg_restore refuses to list it) or signal-<name> (writes
# part of the dump, then sends the same).
cat >"$work_directory/answers" <<'ANSWERS'
# interrupt_run <signal>: sends it to the mise run alone, as a supervisor that knows only its child does, and returns
# once it reached the task. The task, this call's parent, sleeps in its wait for the call, so only a signal wakes it and
# adds to its switches; a task the signal does not reach goes on after five seconds.
switches() { awk '$1 == "voluntary_ctxt_switches:" { print $2 }' "/proc/$PPID/status"; }
interrupt_run() {
  local asleep
  until grep -q '^State:.S' "/proc/$PPID/status"; do sleep 0.01; done
  asleep="$(switches)"
  kill -"$1" "$(cat "$FAKE_STATE/run")"
  for _ in $(seq 500); do
    [ "$(switches)" = "$asleep" ] || return 0
    sleep 0.01
  done
}
answer() {
  case " $* " in
    *" pg_dump "*)
      echo "a partial or whole dump"
      case "$FAKE_DUMP" in
        works | unlisted) return 0 ;;
        fails) echo "pg_dump: error: a row of the realm" >&2 ;;
        signal-*) interrupt_run "${FAKE_DUMP#signal-}" ;;
      esac
      exit 1 ;;
    *" pg_restore --list"*)
      cat >/dev/null
      [ "$FAKE_DUMP" != unlisted ] || { echo "pg_restore: error: a row of the realm" >&2; exit 1; }
      return 0 ;;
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
        signal-*) touch "$FAKE_STATE/joined"; interrupt_run "${FAKE_JOIN#signal-}" ;;
      esac ;;
    "delete groups/old-id "*) touch "$FAKE_STATE/old-group-deleted" ;;
    *) return 1 ;;
  esac
}
ANSWERS
export FAKE_ANSWERS="$work_directory/answers"
install_fake_kcadm "$work_directory/bin"

# The run has a terminal as its input, as in an operator's shell, where mise passes a signal to its own child alone.
# The pipe ends only with the last process that holds it, so a task that outlives its mise run has finished too.
cat >"$work_directory/run-in-terminal" <<'RUN'
set -euo pipefail
cd "$repository_root"
(echo "$BASHPID" >"$FAKE_STATE/run" && exec mise run keycloak:move-members /old-group /new-group \
  "$(realpath --relative-to="$repository_root" "$dump_file")" --delete-old) 2>&1 | cat >"$output_file"
RUN
export repository_root work_directory

show_output() { sed 's/^/  /' "$output_file" >&2; }
# run_task <case name> <join: as FAKE_JOIN> <dump: as FAKE_DUMP> [<dump file name>]: moves /old-group to /new-group with
# --delete-old and the dump's path relative to the repository's root, where it calls from; sets status, output_file,
# dump_file and FAKE_STATE.
run_task() {
  export FAKE_STATE="$work_directory/state-$1" FAKE_JOIN="$2" FAKE_DUMP="$3"
  mkdir "$FAKE_STATE"
  export output_file="$work_directory/output-$1" dump_file="$work_directory/${4:-dump-$1}"
  status=0
  script --quiet --return --command 'bash "$work_directory/run-in-terminal"' /dev/null </dev/null || status=$?
  [ -e "$FAKE_STATE/signed-in" ] || { show_output; fail "$1: the task never signed in"; }
  [ -e "$FAKE_STATE/config-removed" ] || { show_output; fail "$1: the sign-in file was not removed"; }
}
# rolled_back <what failed> [<dump path as the line spells it>]: the run failed, kept the old group and named the rollback
# with its own dump.
rolled_back() {
  [ "$status" != 0 ] || { show_output; fail "$1 exited 0"; }
  [ ! -e "$FAKE_STATE/old-group-deleted" ] || { show_output; fail "$1 deleted the old group"; }
  grep -qF "mise run db:load-dump keycloak ${2:-$dump_file} rolls back" "$output_file" ||
    { show_output; fail "$1 does not name the rollback"; }
  [ -s "$dump_file" ] || { show_output; fail "$1 left no dump to roll back to"; }
}
# nothing_moved <what failed> <expected message>: the run failed, left no dump, moved and deleted nothing and said so.
nothing_moved() {
  [ "$status" != 0 ] || { show_output; fail "$1 exited 0"; }
  [ ! -e "$dump_file" ] || { show_output; fail "$1 left its file"; }
  [ ! -e "$FAKE_STATE/joined" ] && [ ! -e "$FAKE_STATE/old-group-deleted" ] ||
    { show_output; fail "$1 moved or deleted something"; }
  grep -qF "$2" "$output_file" || { show_output; fail "$1 does not say '$2'"; }
}

run_task takes takes works
[ "$status" = 0 ] && [ -e "$FAKE_STATE/old-group-deleted" ] ||
  { show_output; fail "a join that takes did not end with the old group deleted"; }
grep -qF "old group: 1 members; new group: 1 members, every one of the old group among them" "$output_file" ||
  { show_output; fail "the move does not print the counts"; }
grep -qF "keycloak dumped to $dump_file;" "$output_file" ||
  { show_output; fail "the move does not name its dump's absolute path"; }
if grep -qF member-id "$output_file"; then show_output; fail "the move prints a member's id"; fi
echo "a join that takes prints the counts, no member, and deletes the old group"

run_task join-fails fails works
rolled_back "a join that fails"
grep -qF "could not join /new-group" "$output_file" || { show_output; fail "the failed join is not named"; }
echo "a join that fails leaves the old group and names the rollback"

run_task spaced-name fails works "dump with spaces"
rolled_back "a join that fails after a dump whose name has spaces" "$work_directory/dump\\ with\\ spaces"
echo "the rollback line quotes a dump's path that has spaces"

run_task join-ignored is-ignored works
rolled_back "a join that does not take"
grep -qF "not every member of /old-group is in /new-group" "$output_file" ||
  { show_output; fail "the check after the join is not named"; }
echo "a join that reports success and does not take leaves the old group and names the rollback"

run_task dump-fails takes fails
nothing_moved "a failed dump" "nothing moved"
if grep -qF "a row of the realm" "$output_file"; then show_output; fail "pg_dump's message is printed"; fi
echo "a failed dump deletes its file, moves nothing and keeps pg_dump's message in its log"

run_task dump-unlisted takes unlisted
nothing_moved "a dump pg_restore cannot list" "pg_restore cannot list the dump"
if grep -qF "a row of the realm" "$output_file"; then show_output; fail "pg_restore's message is printed"; fi
echo "a dump pg_restore cannot list is deleted and moves nothing"

run_task dump-interrupted takes signal-INT
nothing_moved "an interrupted dump" "interrupted, so $dump_file is deleted; nothing moved"
echo "an interrupt during the dump deletes its file and moves nothing"

for signal in INT TERM HUP; do
  run_task "interrupted-$signal" "signal-$signal" works
  rolled_back "an interrupt by SIG$signal after a join"
  grep -qF "interrupted; mise run db:load-dump" "$output_file" ||
    { show_output; fail "an interrupt by SIG$signal is not named"; }
  echo "an interrupt by SIG$signal after a join removes the sign-in file and names the rollback"
done

# refused_at_once <case name> <caller's directory in the repository> <old> <new> <file> <reason it names>: refused with
# that reason and nothing moved, before any dump.
refused_at_once() {
  export FAKE_STATE="$work_directory/state-$1" FAKE_JOIN=takes FAKE_DUMP=works
  mkdir "$FAKE_STATE"
  output_file="$work_directory/output-$1"
  status=0
  (cd "$repository_root/$2" && mise run keycloak:move-members "$3" "$4" "$5") >"$output_file" 2>&1 || status=$?
  [ "$status" != 0 ] || { show_output; fail "$1 exited 0"; }
  grep -qF -- "$6; nothing moved" "$output_file" || { show_output; fail "$1 is not refused with '$6'"; }
  [ ! -e "$FAKE_STATE/joined" ] || { show_output; fail "$1 moved a member"; }
}
inside=tests/keycloak/inside-the-checkout.dump
refused_at_once file-inside tests/keycloak /old-group /new-group "${inside##*/}" \
  "$repository_root/$inside lies inside the repository's checkout"
[ ! -e "$repository_root/$inside" ] && [ ! -e "$repository_root/${inside##*/}" ] ||
  { show_output; fail "a refused file inside the checkout was written"; }
echo "a relative file is the caller's and, inside the checkout, refused before anything is written"
outside="$work_directory/no-slash.dump"
refused_at_once old-without-slash . old-group /new-group "$outside" "old-group is no group path, which starts with /"
refused_at_once new-without-slash . /old-group new-group "$outside" "new-group is no group path, which starts with /"
[ ! -e "$outside" ] || { show_output; fail "a refused group path left a dump"; }
echo "a group path without a leading slash is refused before the dump"
